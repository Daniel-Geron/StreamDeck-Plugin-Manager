# StreamDeck Plugin Manager: enable/disable Stream Deck plugins.
# Disabled plugins are moved to %APPDATA%\Elgato\StreamDeck\Plugins-disabled
# (nothing is deleted), so Stream Deck won't load or run them.

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Win32 -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
[void][Win32.Dpi]::SetProcessDPIAware()
[System.Windows.Forms.Application]::EnableVisualStyles()

$root        = Join-Path $env:APPDATA 'Elgato\StreamDeck'
$enabledDir  = Join-Path $root 'Plugins'
$disabledDir = Join-Path $root 'Plugins-disabled'
$replacedDir = Join-Path $disabledDir '_replaced copies'   # old duplicates go here instead of being deleted
$profilesDir = Join-Path $root 'ProfilesV3'
$logsDir     = Join-Path $root 'logs'
$namesFile   = Join-Path $PSScriptRoot 'plugin-names.json'  # names remembered from earlier runs
$defaultExe  = Join-Path $env:ProgramFiles 'Elgato\StreamDeck\StreamDeck.exe'
$bundledDir  = Join-Path (Split-Path $defaultExe) 'Distributables'
if (-not (Test-Path $disabledDir)) { New-Item -ItemType Directory $disabledDir | Out-Null }

# ---- Plugin names
# Marketplace plugins have encrypted manifests, so their names come from elsewhere: Stream Deck's logs
# ("Plugin 'Bluetooth Buddy' [...][com.flowkits.bluetooth]") and profiles (every key records its plugin's name).
# Logs rotate and disabled plugins drop out of them, so names found are kept in plugin-names.json.
function Get-KnownNames {
    $names = @{}
    try {
        $saved = Get-Content $namesFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
        foreach ($p in $saved.PSObject.Properties) { $names[$p.Name] = $p.Value }
    } catch {}
    $before = ($names.GetEnumerator() | Sort-Object Key | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join '|'

    Get-ChildItem $logsDir -Filter 'StreamDeck*.log' -ErrorAction SilentlyContinue |
        Select-String -Pattern "Plugin '([^']+)' \[[^\]]+\]\[([^\]]+)\]" -AllMatches |
        ForEach-Object { foreach ($m in $_.Matches) {
            $n = $m.Groups[1].Value.Trim(); if ($n) { $names[$m.Groups[2].Value] = $n }
        } }

    foreach ($u in $script:usage.Values) { if ($u.Name) { $names[$u.Id] = $u.Name } }

    $after = ($names.GetEnumerator() | Sort-Object Key | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join '|'
    if ($after -ne $before) {
        $ordered = [ordered]@{}; foreach ($k in ($names.Keys | Sort-Object)) { $ordered[$k] = $names[$k] }
        try { $ordered | ConvertTo-Json | Set-Content $namesFile -Encoding UTF8 } catch {}
    }
    $names
}

# ---- Which plugins are on keys
# Each action in a profile page records { "Plugin": { "Name", "UUID", "Version" } }.
function Get-KeyUsage {
    $usage = @{}
    Get-ChildItem $profilesDir -Directory -Filter '*.sdProfile' -ErrorAction SilentlyContinue | ForEach-Object {
        $profileName = $_.Name
        try { $profileName = (Get-Content (Join-Path $_.FullName 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json).Name } catch {}
        Get-ChildItem (Join-Path $_.FullName 'Profiles') -Recurse -Filter 'manifest.json' -ErrorAction SilentlyContinue | ForEach-Object {
            $text = Get-Content $_.FullName -Raw -Encoding UTF8
            foreach ($m in [regex]::Matches($text, '"Plugin":\{[^{}]*\}')) {
                try { $p = ($m.Value.Substring(9) | ConvertFrom-Json) } catch { continue }
                if (-not $p.UUID) { continue }
                if (-not $usage.ContainsKey($p.UUID)) {
                    $usage[$p.UUID] = [pscustomobject]@{ Id = $p.UUID; Name = $p.Name; Count = 0; Profiles = New-Object System.Collections.Generic.List[string] }
                }
                $u = $usage[$p.UUID]; $u.Count++
                if (-not $u.Profiles.Contains($profileName)) { $u.Profiles.Add($profileName) }
            }
        }
    }
    $usage
}

# Last resort for a name: "WindowsMoverRunner.exe" -> "Windows Mover", "com.viddie.dice" -> "Dice"
function Guess-Name($path, $id) {
    $exe = Get-ChildItem $path -Filter '*.exe' -ErrorAction SilentlyContinue |
        Where-Object { $_.BaseName -ne $id -and $_.BaseName -match '^[A-Z]' } | Select-Object -First 1
    if ($exe) { return (($exe.BaseName -replace 'Runner$') -creplace '(?<=[a-z])(?=[A-Z])', ' ') }
    $last = ($id -split '\.')[-1] -replace '[-_]', ' '
    (Get-Culture).TextInfo.ToTitleCase($last)
}

# Entries left out of the list, because enabling/disabling them does nothing:
# - folders without a manifest.json: leftovers of an uninstalled plugin, Stream Deck can't load them
# - packages bundled with Stream Deck (Tutorial, Icon Library): it reinstalls them on every start
function Test-Manageable($folder) {
    (Test-Path (Join-Path $folder.FullName 'manifest.json')) -and
    -not (Test-Path (Join-Path $bundledDir ($folder.Name -replace '\.sdPlugin$', '.streamDeckPlugin')))
}

function Get-Plugins {
    $script:usage = Get-KeyUsage
    $names = Get-KnownNames
    $result = [ordered]@{}
    foreach ($pair in @(@($enabledDir, $true), @($disabledDir, $false))) {
        Get-ChildItem $pair[0] -Directory -Filter '*.sdPlugin' -ErrorAction SilentlyContinue | Where-Object { Test-Manageable $_ } | ForEach-Object {
            # The same plugin in both folders (e.g. reinstalled from the Marketplace after being disabled):
            # show the enabled one, and remember the old disabled copy
            if (-not $pair[1] -and $result.Contains($_.Name)) { $result[$_.Name].StaleCopy = $_.FullName; return }

            $m = $null; $loc = $null
            $manifestPath = Join-Path $_.FullName 'manifest.json'
            try { $m = Get-Content $manifestPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch {}
            try { $loc = Get-Content (Join-Path $_.FullName 'en.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch {}
            $id = $_.Name -replace '\.sdPlugin$'
            $name = @($m.Name, $loc.Name, $names[$id]) | Where-Object { $_ -and "$_".Trim() } | Select-Object -First 1
            if (-not $name) { $name = Guess-Name $_.FullName $id }
            $u = $script:usage[$id]
            $result[$_.Name] = [pscustomobject]@{
                Folder    = $_.Name
                Path      = $_.FullName
                Id        = $id
                Name      = "$name".Trim()
                Version   = $m.Version
                Author    = if ($m.Author) { $m.Author } else { ($id -split '\.')[1] }
                Enabled   = $pair[1]
                Keys      = if ($u) { $u.Count } else { 0 }
                Profiles  = if ($u) { $u.Profiles -join ', ' } else { '' }
                StaleCopy = $null
            }
        }
    }
    $result.Values
}

function Get-Notes($p) {
    $notes = @()
    if ($p.StaleCopy) { $notes += 'Older copy also in Plugins-disabled' }
    $notes -join '; '
}

# ---- UI
$form = New-Object System.Windows.Forms.Form
$form.Text = 'StreamDeck Plugin Manager'
$g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $scale = $g.DpiX / 96; $g.Dispose()   # sizes below are for 100% display scaling
$form.Size = New-Object System.Drawing.Size([int](1060 * $scale), [int](600 * $scale))
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

$list = New-Object System.Windows.Forms.ListView
$list.View = 'Details'; $list.CheckBoxes = $true; $list.FullRowSelect = $true
$list.Dock = 'Fill'; $list.Sorting = 'None'; $list.ShowItemToolTips = $true

# Column header text, width, and how it sorts (a property, or a script block)
$columns = @(
    @{ Title = 'Plugin';  Width = 240; Key = { $_.Name } },
    @{ Title = 'Status';  Width = 90;  Key = { -not $script:wanted[$_.Folder] } },   # enabled first
    @{ Title = 'On keys'; Width = 80;  Key = { -$_.Keys } },                         # most used first
    @{ Title = 'Version'; Width = 80;  Key = { [string]$_.Version } },
    @{ Title = 'Author';  Width = 130; Key = { [string]$_.Author } },
    @{ Title = 'Notes';   Width = 230; Key = { Get-Notes $_ } },
    @{ Title = 'Folder';  Width = 190; Key = { $_.Folder } }
)
foreach ($c in $columns) { [void]$list.Columns.Add($c.Title, [int]($c.Width * $scale)) }

$bottom = New-Object System.Windows.Forms.FlowLayoutPanel
$bottom.Dock = 'Bottom'; $bottom.FlowDirection = 'RightToLeft'; $bottom.AutoSize = $true
$bottom.Padding = New-Object System.Windows.Forms.Padding(6)

$apply = New-Object System.Windows.Forms.Button
$apply.Text = 'Apply && restart Stream Deck'; $apply.AutoSize = $true; $apply.Enabled = $false
$reload = New-Object System.Windows.Forms.Button
$reload.Text = 'Reload'; $reload.AutoSize = $true
$openDir = New-Object System.Windows.Forms.Button
$openDir.Text = 'Open folder'; $openDir.AutoSize = $true
$status = New-Object System.Windows.Forms.Label
$status.AutoSize = $true; $status.Padding = New-Object System.Windows.Forms.Padding(0, 7, 20, 0)
$bottom.Controls.AddRange(@($apply, $reload, $openDir, $status))

$form.Controls.Add($list)
$form.Controls.Add($bottom)

$script:plugins = @()
$script:wanted = @{}      # folder -> checked (what the user wants), kept while re-sorting
$script:sortColumn = 0
$script:sortDescending = $false
$script:filling = $false

function Get-StatusText($p) {
    $want = $script:wanted[$p.Folder]
    if ($want -eq $p.Enabled) { if ($p.Enabled) { 'Enabled' } else { 'Disabled' } }
    elseif ($want) { [char]0x2192 + ' Enable' } else { [char]0x2192 + ' Disable' }
}

function Update-Pending {
    $changes = @($script:plugins | Where-Object { $script:wanted[$_.Folder] -ne $_.Enabled })
    $n = $changes.Count
    $keys = ($changes | Where-Object { $_.Enabled } | Measure-Object Keys -Sum).Sum
    $apply.Enabled = $n -gt 0
    $status.Text = if ($n) {
        $(if ($n -eq 1) { '1 pending change' } else { "$n pending changes" }) +
        $(if ($keys) { " - $keys key$(if ($keys -ne 1) { 's' }) will stop working" })
    } elseif (-not $script:plugins) { "No plugins found in $enabledDir" } else { '' }
}

function Fill-List {
    $script:filling = $true
    for ($i = 0; $i -lt $columns.Count; $i++) {
        $arrow = if ($i -eq $script:sortColumn) { if ($script:sortDescending) { ' ' + [char]0x25BC } else { ' ' + [char]0x25B2 } } else { '' }
        $list.Columns[$i].Text = $columns[$i].Title + $arrow
    }
    $sorted = $script:plugins | Sort-Object -Property @(
        @{ Expression = $columns[$script:sortColumn].Key; Descending = $script:sortDescending },
        @{ Expression = { $_.Name } }
    )
    $list.BeginUpdate(); $list.Items.Clear()
    foreach ($p in $sorted) {
        $it = New-Object System.Windows.Forms.ListViewItem($p.Name)
        [void]$it.SubItems.Add((Get-StatusText $p))
        [void]$it.SubItems.Add($(if ($p.Keys) { "Yes ($($p.Keys))" } else { 'No' }))
        [void]$it.SubItems.Add([string]$p.Version)
        [void]$it.SubItems.Add([string]$p.Author)
        [void]$it.SubItems.Add((Get-Notes $p))
        [void]$it.SubItems.Add($p.Folder)
        $it.Checked = $script:wanted[$p.Folder]
        if (-not $p.Enabled) { $it.ForeColor = [System.Drawing.Color]::Gray }
        $tips = @()
        if ($p.Keys) { $tips += "On keys in: $($p.Profiles)" } else { $tips += 'Not on any key' }
        if (Get-Notes $p) { $tips += Get-Notes $p }
        $tips += "ID: $($p.Id)"
        $it.ToolTipText = $tips -join "`n"
        $it.Tag = $p
        [void]$list.Items.Add($it)
    }
    $list.EndUpdate()
    $script:filling = $false
    Update-Pending
}

function Load-List {
    $form.UseWaitCursor = $true
    $script:plugins = @(Get-Plugins)
    $script:wanted = @{}
    foreach ($p in $script:plugins) { $script:wanted[$p.Folder] = $p.Enabled }
    Fill-List
    $form.UseWaitCursor = $false
}

$list.Add_ColumnClick({
    param($s, $e)
    if ($e.Column -eq $script:sortColumn) { $script:sortDescending = -not $script:sortDescending }
    else { $script:sortColumn = $e.Column; $script:sortDescending = $false }
    Fill-List
})
$list.Add_ItemChecked({
    param($s, $e)
    if ($script:filling) { return }
    $p = $e.Item.Tag
    $script:wanted[$p.Folder] = $e.Item.Checked
    $e.Item.SubItems[1].Text = Get-StatusText $p
    Update-Pending
})
$reload.Add_Click({ Load-List })
$openDir.Add_Click({ Start-Process explorer.exe $root })

# Moves a folder, retrying for a few seconds in case a file in it is still being released
function Move-Folder($from, $to) {
    for ($i = 1; ; $i++) {
        try { Move-Item -LiteralPath $from -Destination $to -ErrorAction Stop; return }
        catch { if ($i -ge 5) { throw }; Start-Sleep -Milliseconds 700 }
    }
}

# Processes of the given plugins: their own exes, and Stream Deck's Node.js running their scripts
function Get-PluginProcesses($paths) {
    $nodeDir = (Join-Path $root 'NodeJS') + '\'
    Get-CimInstance Win32_Process | Where-Object {
        $exePath = $_.ExecutablePath; $cmd = $_.CommandLine
        if (-not $exePath) { return $false }
        foreach ($path in $paths) {
            if ($exePath.StartsWith("$path\", 'OrdinalIgnoreCase')) { return $true }
            if ($exePath.StartsWith($nodeDir, 'OrdinalIgnoreCase') -and $cmd -and
                $cmd.IndexOf("$path\", [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
        }
        $false
    }
}

# Waits until no StreamDeck process is listed. A killed process can stay listed for a moment
# after Wait-Process returns, so poll instead of trusting one check.
function Wait-StreamDeckGone($seconds = 10) {
    $until = (Get-Date).AddSeconds($seconds)
    while (Get-Process StreamDeck -ErrorAction SilentlyContinue) {
        if ((Get-Date) -gt $until) { return $false }
        Start-Sleep -Milliseconds 250
    }
    $true
}

$apply.Add_Click({
    $changes = @($script:plugins | Where-Object { $script:wanted[$_.Folder] -ne $_.Enabled })
    if (-not $changes) { return }
    $form.UseWaitCursor = $true; $bottom.Enabled = $false; $list.Enabled = $false
    $status.Text = 'Closing Stream Deck...'; $form.Refresh()

    $errors = @()
    $sd = @(Get-Process StreamDeck -ErrorAction SilentlyContinue)
    $exe = if ($sd -and $sd[0].Path) { $sd[0].Path } else { $defaultExe }
    try {
        if ($sd) {
            $sd | Stop-Process -Force -ErrorAction SilentlyContinue
            if (-not (Wait-StreamDeckGone 10)) { throw "Stream Deck couldn't be closed, so nothing was changed." }
        }
        Get-PluginProcesses @($changes | ForEach-Object { $_.Path }) |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

        $status.Text = 'Moving plugins...'; $form.Refresh()
        foreach ($p in $changes) {
            $dest = Join-Path $(if ($script:wanted[$p.Folder]) { $enabledDir } else { $disabledDir }) $p.Folder
            try {
                if (Test-Path -LiteralPath $dest) {
                    # An older copy or leftover files are in the way: keep them, but out of the way
                    if (-not (Test-Path -LiteralPath $replacedDir)) { New-Item -ItemType Directory $replacedDir | Out-Null }
                    Move-Folder $dest (Join-Path $replacedDir ('{0} (replaced {1:yyyy-MM-dd HH-mm-ss})' -f $p.Folder, (Get-Date)))
                }
                Move-Folder $p.Path $dest
            } catch { $errors += "$($p.Name): $($_.Exception.Message)" }
        }
    } catch { $errors += $_.Exception.Message }
    finally {
        # --runinbk: start in the tray, as at sign-in, instead of opening the Stream Deck window
        if ($sd -and (Wait-StreamDeckGone 3)) {
            try { Start-Process $exe '--runinbk' -ErrorAction Stop } catch { $errors += "Stream Deck couldn't be restarted: $($_.Exception.Message)" }
        }
        $form.UseWaitCursor = $false; $bottom.Enabled = $true; $list.Enabled = $true
    }
    Load-List
    if ($errors) {
        [void][System.Windows.Forms.MessageBox]::Show($form, ($errors -join "`n"), 'Some changes could not be made', 'OK', 'Warning')
    } else {
        $status.Text = 'Done' + $(if ($sd) { ' - Stream Deck restarted' } else { '' })
    }
})

if ($env:SDPM_NO_UI) { return }   # lets the data functions be tested without opening the window

# Opened twice: bring up the window that's already open
$first = $false
$mutex = New-Object System.Threading.Mutex($true, 'StreamDeckPluginManager', [ref]$first)
if (-not $first) { [void](New-Object -ComObject WScript.Shell).AppActivate($form.Text); return }

Load-List
[void]$form.ShowDialog()
