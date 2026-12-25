Set-StrictMode -Version Latest

function Resolve-AgyTasksQueueDir {
    param([string]$QueueDir = '')
    if ([string]::IsNullOrWhiteSpace($QueueDir)) {
        return (Join-Path $env:LOCALAPPDATA 'agy-tasks')
    }
    return [Environment]::ExpandEnvironmentVariables($QueueDir)
}

function Write-Utf8NoBom {
    param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding $false))
}

function Get-JsonProp {
    param($Obj, [string]$Name, $Default = '')
    if ($null -ne $Obj -and ($Obj.PSObject.Properties.Name -contains $Name) -and $null -ne $Obj.$Name) {
        return $Obj.$Name
    }
    return $Default
}

function Parse-IsoUtc {
    param($Value, [datetime]$FallbackUtc)
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) { return $FallbackUtc }
    try {
        if ($Value -is [DateTimeOffset]) { return $Value.UtcDateTime }
        if ($Value -is [DateTime]) { return $Value.ToUniversalTime() }
        return [DateTimeOffset]::Parse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture).UtcDateTime
    } catch { return $FallbackUtc }
}

function Clear-AgyExpiredDoneTasks {
    param([string]$QueueDir = '', [int]$RetentionDays = 7)
    $doneDir = Join-Path (Resolve-AgyTasksQueueDir $QueueDir) 'done'
    if (-not (Test-Path -LiteralPath $doneDir)) { return 0 }
    $cutoff = (Get-Date).ToUniversalTime().AddDays(-[math]::Abs($RetentionDays))
    $removed = 0
    foreach ($file in @(Get-ChildItem -LiteralPath $doneDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $stampUtc = $file.LastWriteTimeUtc
        try {
            $data = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            $stampUtc = Parse-IsoUtc (Get-JsonProp $data 'completedAt' '') $file.LastWriteTimeUtc
        } catch { }
        if ($stampUtc -lt $cutoff) {
            Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue
            $removed++
        }
    }
    return $removed
}

function Get-AgyOpenTasks {
    param(
        [string]$QueueDir = '',
        [string]$Trigger = '',
        [switch]$IncludeExpired,
        [ValidateSet('Newest', 'Oldest')][string]$SortOrder = 'Newest'
    )
    $openDir = Join-Path (Resolve-AgyTasksQueueDir $QueueDir) 'open'
    if (-not (Test-Path -LiteralPath $openDir)) { return @() }
    $nowUtc = (Get-Date).ToUniversalTime()
    $trigFilter = $Trigger.Trim().ToLowerInvariant()
    $items = New-Object System.Collections.Generic.List[object]

    foreach ($file in @(Get-ChildItem -LiteralPath $openDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        try {
            $d = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            Write-Warning "[agy-tasks] Skipping invalid JSON: $($file.FullName)"
            continue
        }
        $trigs = @(@(Get-JsonProp $d 'triggers' @()) | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() } | Where-Object { $_ })
        if ($trigFilter -and -not ($trigs -contains $trigFilter)) { continue }

        $expRaw = Get-JsonProp $d 'expiresAt' $null
        if (-not $IncludeExpired -and $null -ne $expRaw -and -not [string]::IsNullOrWhiteSpace([string]$expRaw)) {
            if ((Parse-IsoUtc $expRaw $nowUtc.AddYears(1)) -lt $nowUtc) { continue }
        }
        $sortUtc = Parse-IsoUtc (Get-JsonProp $d 'createdAt' '') $file.LastWriteTimeUtc
        $items.Add([pscustomobject]@{
            Path           = $file.FullName
            Id             = [string](Get-JsonProp $d 'id' $file.BaseName)
            Title          = [string](Get-JsonProp $d 'title' (Get-JsonProp $d 'label' $file.BaseName))
            Triggers       = @($trigs)
            DedupeKey      = [string](Get-JsonProp $d 'dedupeKey' '')
            Command        = [string](Get-JsonProp $d 'command' '')
            Cwd            = [string](Get-JsonProp $d 'cwd' '')
            Prompt         = [string](Get-JsonProp $d 'prompt' '')
            ConversationId = [string](Get-JsonProp $d 'conversationId' '')
            CreatedAt      = [string](Get-JsonProp $d 'createdAt' '')
            ExpiresAt      = if ($null -ne $expRaw) { [string]$expRaw } else { '' }
            AgeMinutes     = [math]::Round(($nowUtc - $sortUtc).TotalMinutes, 1)
            SortTime       = $sortUtc
        })
    }

    if ($SortOrder -eq 'Oldest') {
        return @($items.ToArray() | Sort-Object -Property SortTime)
    }
    return @($items.ToArray() | Sort-Object -Property SortTime -Descending)
}

function Clear-AgyExpiredOpenTasks {
    param([string]$QueueDir = '')
    $nowUtc = (Get-Date).ToUniversalTime()
    $removed = 0
    foreach ($existing in @(Get-AgyOpenTasks -QueueDir $QueueDir -IncludeExpired)) {
        if (-not [string]::IsNullOrWhiteSpace($existing.ExpiresAt)) {
            if ((Parse-IsoUtc $existing.ExpiresAt $nowUtc.AddYears(1)) -lt $nowUtc) {
                Remove-Item -LiteralPath $existing.Path -Force -ErrorAction SilentlyContinue
                $removed++
            }
        }
    }
    return $removed
}

function Remove-AgyDuplicateOpenTasks {
    param(
        [string]$QueueDir = '',
        [string]$DedupeKey = '',
        [string]$Command = '',
        [string]$Cwd = ''
    )
    $normCmd = $Command.Trim()
    $normCwd = $Cwd.Trim().TrimEnd('\', '/')
    $removed = 0
    foreach ($existing in @(Get-AgyOpenTasks -QueueDir $QueueDir -IncludeExpired)) {
        $isDup = $false
        if (-not [string]::IsNullOrWhiteSpace($DedupeKey)) {
            if ($existing.DedupeKey -and $existing.DedupeKey.Equals($DedupeKey, [System.StringComparison]::OrdinalIgnoreCase)) {
                $isDup = $true
            }
        }
        if (-not $isDup -and -not [string]::IsNullOrWhiteSpace($normCmd)) {
            $exCmd = $existing.Command.Trim()
            $exCwd = $existing.Cwd.Trim().TrimEnd('\', '/')
            if ($exCmd.Equals($normCmd, [System.StringComparison]::OrdinalIgnoreCase) -and
                $exCwd.Equals($normCwd, [System.StringComparison]::OrdinalIgnoreCase)) {
                $isDup = $true
            }
        }
        if ($isDup) {
            Remove-Item -LiteralPath $existing.Path -Force -ErrorAction SilentlyContinue
            $removed++
        }
    }
    return $removed
}

function Add-AgyTask {
    param(
        [string]$QueueDir = '',
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string[]]$Triggers,
        [string]$Command = '',
        [string]$Cwd = '',
        [string]$Prompt = '',
        [string]$DedupeKey = '',
        [string]$ConversationId = '',
        [double]$ExpiresHours = 0
    )
    $normTrigs = @($Triggers | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ } | Select-Object -Unique)
    if ($normTrigs.Count -eq 0) { throw 'At least one trigger is required.' }

    $root = Resolve-AgyTasksQueueDir $QueueDir
    $openDir = Join-Path $root 'open'
    New-Item -ItemType Directory -Path $openDir -Force | Out-Null

    Clear-AgyExpiredOpenTasks -QueueDir $root | Out-Null
    Remove-AgyDuplicateOpenTasks -QueueDir $root -DedupeKey $DedupeKey -Command $Command -Cwd $Cwd | Out-Null

    $now = [DateTimeOffset]::Now
    $id = "$($now.ToString('yyyyMMdd-HHmmss-fff'))-$([guid]::NewGuid().ToString('N').Substring(0, 6))"
    $expiresAt = if ($ExpiresHours -gt 0) { $now.AddHours($ExpiresHours).ToString('o') } else { $null }
    $obj = [ordered]@{
        id             = $id
        title          = $Title
        triggers       = @($normTrigs)
        dedupeKey      = $DedupeKey
        command        = $Command
        cwd            = $Cwd
        prompt         = $Prompt
        conversationId = $ConversationId
        createdAt      = $now.ToString('o')
        expiresAt      = $expiresAt
    }
    $path = Join-Path $openDir "$id.json"
    Write-Utf8NoBom -Path $path -Text ($obj | ConvertTo-Json -Depth 5)
    Clear-AgyExpiredDoneTasks -QueueDir $root | Out-Null
    return [pscustomobject]@{ Id = $id; Path = $path; Title = $Title; Triggers = $normTrigs; DedupeKey = $DedupeKey }
}

function Complete-AgyTask {
    param(
        [string]$QueueDir = '',
        [Parameter(Mandatory)][string]$IdOrKey,
        [string]$CompletedBy = 'chat',
        [string]$Outcome = '',
        [ValidateSet('done', 'cancelled')][string]$Status = 'done'
    )
    $root = Resolve-AgyTasksQueueDir $QueueDir
    $doneDir = Join-Path $root 'done'
    $completed = New-Object System.Collections.Generic.List[string]
    foreach ($t in @(Get-AgyOpenTasks -QueueDir $root -IncludeExpired)) {
        $base = [System.IO.Path]::GetFileNameWithoutExtension($t.Path)
        $match = $t.Id.Equals($IdOrKey, [System.StringComparison]::OrdinalIgnoreCase) -or
                 $base.Equals($IdOrKey, [System.StringComparison]::OrdinalIgnoreCase) -or
                 ($t.DedupeKey -and $t.DedupeKey.Equals($IdOrKey, [System.StringComparison]::OrdinalIgnoreCase))
        if (-not $match) { continue }

        New-Item -ItemType Directory -Path $doneDir -Force | Out-Null
        $payload = [ordered]@{
            id             = $t.Id
            title          = $t.Title
            triggers       = @($t.Triggers)
            dedupeKey      = $t.DedupeKey
            command        = $t.Command
            cwd            = $t.Cwd
            prompt         = $t.Prompt
            conversationId = $t.ConversationId
            createdAt      = $t.CreatedAt
            status         = $Status
            completedAt    = [DateTimeOffset]::Now.ToString('o')
            completedBy    = $CompletedBy
            outcome        = $Outcome
        }
        $dest = Join-Path $doneDir ([System.IO.Path]::GetFileName($t.Path))
        Write-Utf8NoBom -Path $dest -Text ($payload | ConvertTo-Json -Depth 5)
        Remove-Item -LiteralPath $t.Path -Force -ErrorAction SilentlyContinue
        $completed.Add($t.Id)
    }
    Clear-AgyExpiredDoneTasks -QueueDir $root | Out-Null
    return @($completed.ToArray())
}

function Clear-AgyProjectBuildTasks {
    param(
        [string]$QueueDir = '',
        [string]$ProjectName = '',
        [string]$ProjectDir = '',
        [string]$Trigger = 'c',
        [string]$CompletedBy = 'build-cleanup',
        [string]$Outcome = 'Superseded by build/switch'
    )
    $normProj = $ProjectName.Trim()
    $normDir = $ProjectDir.Trim().TrimEnd('\', '/')
    $trig = $Trigger.Trim().ToLowerInvariant()
    if (-not $normProj -and -not $normDir) { return @() }

    $root = Resolve-AgyTasksQueueDir $QueueDir
    $removed = New-Object System.Collections.Generic.List[string]
    foreach ($t in @(Get-AgyOpenTasks -QueueDir $root -IncludeExpired)) {
        if ($trig -and -not ($t.Triggers -contains $trig)) { continue }

        $matched = $false
        if ($normDir) {
            $exCwd = $t.Cwd.Trim().TrimEnd('\', '/')
            if ($exCwd -and $exCwd.Equals($normDir, [System.StringComparison]::OrdinalIgnoreCase)) {
                $matched = $true
            }
        }
        if (-not $matched -and $normProj) {
            if ($t.Title.Equals($normProj, [System.StringComparison]::OrdinalIgnoreCase) -or
                $t.Title.StartsWith("$normProj ", [System.StringComparison]::OrdinalIgnoreCase) -or
                ($t.DedupeKey -and $t.DedupeKey.StartsWith("$normProj-", [System.StringComparison]::OrdinalIgnoreCase))) {
                $matched = $true
            }
        }
        if (-not $matched) { continue }

        if ($trig) {
            $remaining = @($t.Triggers | Where-Object { $_ -ne $trig })
            if ($remaining.Count -gt 0) {
                $data = Get-Content -LiteralPath $t.Path -Raw -Encoding UTF8 | ConvertFrom-Json
                $data.triggers = @($remaining)
                Write-Utf8NoBom -Path $t.Path -Text ($data | ConvertTo-Json -Depth 5)
                $removed.Add($t.Id)
                continue
            }
        }

        $done = @(Complete-AgyTask -QueueDir $root -IdOrKey $t.Id -CompletedBy $CompletedBy -Outcome $Outcome -Status 'cancelled')
        foreach ($id in $done) { $removed.Add($id) }
    }
    return @($removed.ToArray())
}

function Clear-AgyOpenTasks {
    param([string]$QueueDir = '', [string]$Trigger = '')
    $root = Resolve-AgyTasksQueueDir $QueueDir
    $trig = $Trigger.Trim().ToLowerInvariant()
    $count = 0
    foreach ($t in @(Get-AgyOpenTasks -QueueDir $root -IncludeExpired)) {
        if (-not $trig) {
            Remove-Item -LiteralPath $t.Path -Force -ErrorAction SilentlyContinue
            $count++
            continue
        }
        if (-not ($t.Triggers -contains $trig)) { continue }
        $remaining = @($t.Triggers | Where-Object { $_ -ne $trig })
        if ($remaining.Count -eq 0) {
            Remove-Item -LiteralPath $t.Path -Force -ErrorAction SilentlyContinue
        } else {
            $data = Get-Content -LiteralPath $t.Path -Raw -Encoding UTF8 | ConvertFrom-Json
            $data.triggers = @($remaining)
            Write-Utf8NoBom -Path $t.Path -Text ($data | ConvertTo-Json -Depth 5)
        }
        $count++
    }
    return $count
}

function Resolve-AgyTaskSelection {
    <#
    .SYNOPSIS
        Parses a user selection string (e.g. "1 3", "2,4", "1;3+2") into ordered unique 1-based indices.
        Returns an empty array if input is empty or any token is invalid or out of range.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$InputText,
        [Parameter(Mandatory)][int]$MaxIndex
    )
    if ($MaxIndex -lt 1 -or [string]::IsNullOrWhiteSpace($InputText)) {
        return @()
    }
    $tokens = @($InputText.Trim() -split '[\s,;+]+' | Where-Object { $_ -ne '' })
    if ($tokens.Count -eq 0) {
        return @()
    }
    $result = New-Object System.Collections.Generic.List[int]
    foreach ($tok in $tokens) {
        $idx = 0
        if (-not [int]::TryParse($tok, [ref]$idx) -or $idx -lt 1 -or $idx -gt $MaxIndex) {
            return @()
        }
        if (-not $result.Contains($idx)) {
            $result.Add($idx)
        }
    }
    return @($result.ToArray())
}

Export-ModuleMember -Function Resolve-AgyTasksQueueDir, Clear-AgyExpiredDoneTasks, Clear-AgyExpiredOpenTasks, Get-AgyOpenTasks, Add-AgyTask, Complete-AgyTask, Clear-AgyProjectBuildTasks, Clear-AgyOpenTasks, Resolve-AgyTaskSelection
