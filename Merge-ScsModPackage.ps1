Function Resolve-MergePath {
    [CmdletBinding()]
    [OutputType([IO.FileInfo], [IO.DirectoryInfo])]

    Param (
        [Parameter(Mandatory)]
        [String]$Path,

        [Parameter(Mandatory)]
        [ValidateSet('File', 'Directory')]
        [String]$Type
    )

    [String]$Resolved = $Path.Trim().Trim('"')
    If ([String]::IsNullOrWhiteSpace($Resolved)) {Throw "A $($Type.ToLower()) path cannot be empty."}

    $Resolved = ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, $Resolved)), [IO.Path]::GetFullPath($Resolved))[[IO.Path]::IsPathRooted($Resolved)]
    If ($Type -eq 'File') {Return [IO.FileInfo]::New($Resolved)}

    Return [IO.DirectoryInfo]::New($Resolved)
}

Function Get-PackageFormat {
    [CmdletBinding()]
    [OutputType([String])]

    Param (
        [Parameter(Mandatory)]
        [ValidateScript({$_.Exists})]
        [IO.FileInfo]$Path
    )

    Function ConvertTo-EscapedByteString {
        [CmdletBinding()]
        [OutputType([String])]
        
        Param (
            [Parameter(Mandatory, Position = 0)]
            [Byte[]]$Bytes
        )

        [Text.StringBuilder]$Builder = [Text.StringBuilder]::New($Bytes.Length * 2)
        ForEach ($Byte in $Bytes) {
            Switch ($Byte) {
                0x00 {[Void]$Builder.Append('\0'); Break} # Null byte
                0x07 {[Void]$Builder.Append('\a'); Break} # Bell character
                0x08 {[Void]$Builder.Append('\b'); Break} # Backspace character
                0x09 {[Void]$Builder.Append('\t'); Break} # Horizontal tab character
                0x0A {[Void]$Builder.Append('\n'); Break} # Line feed character
                0x0B {[Void]$Builder.Append('\v'); Break} # Vertical tab character
                0x0C {[Void]$Builder.Append('\f'); Break} # Form feed character
                0x0D {[Void]$Builder.Append('\r'); Break} # Carriage return character
                0x1B {[Void]$Builder.Append('\e'); Break} # Escape character
                0x5C {[Void]$Builder.Append('\\'); Break} # Backslash character (to avoid ambiguity)

                {$_ -ge 0x20 -and $_ -le 0x7E} {[Void]$Builder.Append([Char]$_); Break} # Printable ASCII

                Default {[Void]$Builder.AppendFormat('\x{0:X2}', $_); Break} # Hexadecimal escape for other bytes
            }
        }
        Return $Builder.ToString()
    }

    [Byte[]]$Bytes = [Byte[]]::New(4)
    [IO.FileStreamOptions]$Options = @{
        Mode       = [IO.FileMode]::Open
        Access     = [IO.FileAccess]::Read
        Share      = [IO.FileShare]::Read
        Options    = [IO.FileOptions]::SequentialScan
        BufferSize = 4
    }

    Try {
        [IO.FileStream]$Stream = [IO.FileStream]::New($Path, $Options)

        [Int]$TotalRead = 0
        While ($TotalRead -lt $Bytes.Length) {
            [Int]$Read = $Stream.Read($Bytes, $TotalRead, $Bytes.Length - $TotalRead)
            If ($Read -eq 0) {Break}
            $TotalRead += $Read
        }

        If ($TotalRead -lt $Bytes.Length) {Throw 'Package is shorter than four bytes.'}

        Switch ([Convert]::ToHexString($Bytes)) {
            '53435323' {Return 'SCS'}
            '504B0304' {Return 'PKZip'}
            Default {
                [String]$WarningMessage = "Unknown package header '{1}' in '{0}' (Hex: '{2}'; Bytes: {3})"
                [String]$HeaderText     = ConvertTo-EscapedByteString $Bytes
                
                Write-Warning -Message ($WarningMessage -f $Path, $HeaderText, $_, ($Bytes -Join ', '))
                Return
            }
        }
    }
    Catch   {Throw "Failed to read package header from '$Path': $($_.Exception.Message)"}
    Finally {If ($Stream) {$Stream.Dispose()}}
}

Function Import-IniConfig {
    [CmdletBinding()]
    [OutputPath([PSCustomObject])]

    Param (
        [Parameter(Mandatory)]
        [ValidateScript({$_.Exists})]
        [IO.FileInfo]$Path
    )

    [PSCustomObject]$Ini     = [PSCustomObject]@{}
    [PSCustomObject]$Section = $Null
    [String]$SectionName     = $Null
    [Int]$LineNumber         = 0

    [Collections.Generic.HashSet[String]]$Sections = [Collections.Generic.HashSet[String]]::New([StringComparer]::OrdinalIgnoreCase)

    ForEach ($Line in [IO.File]::ReadAllLines($Path)) {
        $LineNumber++
        [String]$Trimmed = $Line.Trim()

        If ([String]::IsNullOrWhiteSpace($Trimmed) -Or $Trimmed.StartsWith(';') -Or $Trimmed.StartsWith('#')) {Continue}

        If ($Trimmed -match '^\s*\[(.+?)\]\s*$') {
            $SectionName = $Matches[1].Trim()
            If ([String]::IsNullOrWhiteSpace($SectionName)) {Throw "Invalid empty section in '$Path' at line $LineNumber."}
            If (-Not $Sections.Add($SectionName))           {Throw "Duplicate INI section '$SectionName' in '$Path' at line $LineNumber."}

            $Section = [PSCustomObject]@{}
            $Ini | Add-Member -MemberType NoteProperty -Name $SectionName -Value $Section -Force
            Continue
        }

        If ($Trimmed -match '^([^=]+?)\s*=\s*(.*)$') {
            If ($Null -eq $Section) {Throw "INI key '$($Matches[1].Trim())' appears before a section in '$Path' at line $LineNumber."}

            [String]$Key   = $Matches[1].Trim()
            [String]$Value = $Matches[2].Trim()
            If ([String]::IsNullOrWhiteSpace($Key)) {Throw "Invalid empty INI key in '$Path' at line $LineNumber."}

            [String[]]$Existing = $Section.PSObject.Properties.Name | Where-Object {$_ -ieq $Key}
            If ($Existing.Count -gt 0) {Throw "Duplicate INI key '$Key' in section '$SectionName' at line $LineNumber."}

            $Section | Add-Member -MemberType NoteProperty -Name $Key -Value $Value
            Continue
        }
        Throw "Malformed INI line in '$Path' at line ${LineNumber}: '$Line'."
    }
    Return $Ini
}

Function Invoke-NativeTool {
    [CmdletBinding()]
    [OutputType([Void])]

    Param (
        [Parameter(Mandatory, Position = 0)]
        [Alias('Exe')]
        [IO.FileInfo]$Executable,

        [Parameter(Mandatory, Position = 1)]
        [Alias('Args')]
        [String[]]$Arguments,

        [Parameter(Position = 2)]
        [Alias('Message', 'Msg')]
        [String]$FailureMessage
    )

    If ([String]::IsNullOrWhiteSpace($FailureMessage)) {[String]$FailureMessage = "Failed to execute native tool:`n   $Executable $($Arguments -Join ' ')"}

    [String[]]$Output = @(& $Executable @Arguments 2>&1)
    [Int]$ExitCode    = $LASTEXITCODE

    If ($ExitCode -ne 0) {
        [String]$Details = (($Output -As [String[]]) -Join "`n   ").Trim()
        If (-Not [String]::IsNullOrWhiteSpace($Details)) {Throw "$FailureMessage`nTool output:`n   $Details"}
        Else                                             {Throw "$FailureMessage (Code $ExitCode)."}
    }
}

Function Clear-MergeDirectory {
    [CmdletBinding()]
    Param (
        [Parameter(Mandatory)]
        [IO.DirectoryInfo]$Directory
    )

    Try {
        $Directory.Refresh()
        If (-Not $Directory.Exists) {
            [Void][IO.Directory]::CreateDirectory($Directory)
            $Directory.Refresh()
            Return
        }

        ForEach ($Item in $Directory.EnumerateFileSystemInfos('*', [IO.SearchOption]::TopDirectoryOnly)) {
            If ($Item -Is [IO.DirectoryInfo]) {[IO.Directory]::Delete($Item, $True)}
            Else                              {[IO.File]::Delete($Item)}
        }
    }
    Catch {Throw "Failed to prepare directory '$Directory': $($_.Exception.Message)"}
}

Function Test-DirectoryOverlap {
    [CmdletBinding()]
    [OutputType([Bool])]
    
    Param (
        [Parameter(Mandatory)][IO.DirectoryInfo]$First,
        [Parameter(Mandatory)][IO.DirectoryInfo]$Second
    )

    [StringComparison]$Comparison = [StringComparison]::OrdinalIgnoreCase

    [String]$A = $First.FullName.TrimEnd('\', '/')
    [String]$B = $Second.FullName.TrimEnd('\', '/')

    Return [Bool]($A.StartsWith($B, $Comparison) -Or $B.StartsWith($A, $Comparison))
}

Function Write-Log {
    [CmdletBinding()]
    [
    Param (
        [Parameter(Mandatory)]
        [String]$Message,

        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [String]$Level = 'INFO',

        [Switch]$Raw
    )

    If (-Not $Raw.IsPresent) {
        [String]$Level = $Level.ToUpper().PadRight(5)
        $Message       = "[{0}] {1} : {2}`n" -f [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'), $Level, $Message
    }

    If ($Script:WriteLog) {
        $Script:LogFile.Refresh()
        If (-Not $Script:LogFile.Exists) {[IO.File]::WriteAllText($Script:LogFile, $Message, $Utf8)}
        Else                             {[IO.File]::AppendAllText($Script:LogFile, $Message, $Utf8)}
    }
    Else {$Script:LogMessages.Add($Message)}
}

Trap {
    [Exception]$Ex = $_.Exception
    While ($Ex) {
        Write-Log $Ex.Message -Level 'ERROR'
        $Ex = $Ex.InnerException
    }
    If ([Environment]::UserInteractive) {Try {[Void][Console]::ReadKey($True)} Catch {}}
    Break
}

#######################################
# Load merge settings
#######################################

[Collections.Generic.List[String]]$LogMessages = @()
[Text.Encoding]$Utf8 = [Text.UTF8Encoding]::New($False)

[IO.FileInfo]$MergeSettings = [IO.Path]::Combine($PSScriptRoot, 'settings.ini')

If (-Not $MergeSettings.Exists) {
    [String]$SettingsContent = @(
        '; Remove ";" to enable merge order once configured (required)',
        ';[MergeOrder]',
        ';1=path/to/directory',
        ';2=./relative/path/to/directory',
        '',
        '[General]',
        'OutputDirectory=./output_directory',
        'MetaDirectory=./meta',
        'PackAfterMerge=true',
        '',
        '[Tools]',
        '; All three paths are mandatory.',
        'Extractor=./extractor.exe',
        'PackerOld=./scs_packer_old.exe',
        'PackerNew=./scs_packer_new.exe',
        '',
        '[Logging]',
        'Enable=true',
        'LogFile=./merge.log',
        '',
        '[OptimizeModPackage]',
        'Enable=false',
        'Path=./Optimize-ModPackage.ps1'
    ) -Join "`n"

    [IO.File]::WriteAllText($MergeSettings, $SettingsContent, $Utf8)

    Write-Host "Created default merge settings at '$MergeSettings'"
    Write-Host "Please review and update the merge settings, then rerun this script."

    If ([Environment]::UserInteractive) {Try {[Void][Console]::ReadKey($True)} Catch {}}
    Exit
}

Write-Log "Loading merge settings from '$MergeSettings'..."
[PSCustomObject]$IniConfig = Import-IniConfig -Path $MergeSettings
Write-Log 'Merge settings loaded successfully.'

########################################
# Validate required sections and settings
########################################

Write-Log "Validating merge settings..."

If ($Null -eq $IniConfig.MergeOrder) {Throw 'Merge order is not defined in the merge settings.'}
If ($Null -eq $IniConfig.General)    {Throw 'General section is not defined in the merge settings.'}
If ($Null -eq $IniConfig.Tools)      {Throw 'Tools section is not defined in the merge settings.'}
If ($Null -eq $IniConfig.Logging)    {Throw 'Logging section is not defined in the merge settings.'}
Else {
    If ([String]::IsNullOrWhiteSpace($IniConfig.Logging.Enable))       {Throw 'Log toggle is not defined in the Logging section.'}
    If ([String]::IsNullOrWhiteSpace($IniConfig.Logging.LogFile))      {Throw 'Log file is not defined in the Logging section.'}
    If ($IniConfig.Logging.Enable -NotIn @('0', '1', 'true', 'false')) {Throw 'Log toggle is not valid in the Logging section.'}

    [Bool]$LogEnabled = [Bool]::Parse($IniConfig.Logging.Enable)
    If ($LogEnabled) {
        [IO.FileInfo]$LogFile = Resolve-MergePath -Path $IniConfig.Logging.LogFile -Type File
        [Bool]$WriteLog       = $True

        If ($LogFile.Exists) {$LogFile.Delete()}

        ForEach ($Message in $LogMessages) {Write-Log -Raw $Message}

        Write-Host "Logging is enabled."
    }
}

If ([String]::IsNullOrWhiteSpace($IniConfig.Tools.Extractor)) {Throw 'Extractor is not defined in the Tools section.'}
If ([String]::IsNullOrWhiteSpace($IniConfig.Tools.PackerOld)) {Throw 'Old Packer is not defined in the Tools section.'}
If ([String]::IsNullOrWhiteSpace($IniConfig.Tools.PackerNew)) {Throw 'New Packer is not defined in the Tools section.'}

[String[]]$OrderKeys    = $IniConfig.MergeOrder.PSObject.Properties.Name
[String]$OutputSetting  = $IniConfig.General.OutputDirectory
[String]$MetaSetting    = $IniConfig.General.MetaDirectory
[String]$PackSetting    = $IniConfig.General.PackAfterMerge
[String]$OmpSetting     = $IniConfig.OptimizeModPackage.Enable
[String]$OmpPathSetting = $IniConfig.OptimizeModPackage.Path

If ($OrderKeys.Count -eq 0)                       {Throw 'Merge order is empty in the merge settings.'}
If ([String]::IsNullOrWhiteSpace($OutputSetting)) {Throw 'Output directory is not defined in the merge settings.'}
If ([String]::IsNullOrWhiteSpace($MetaSetting))   {Throw 'Meta directory is not defined in the merge settings.'}
If ([String]::IsNullOrWhiteSpace($PackSetting))   {Throw 'Pack after merge setting is not defined in the merge settings.'}

If ($Null -ne $IniConfig.OptimizeModPackage) {
    If ([String]::IsNullOrWhiteSpace($OmpSetting))     {Throw 'OptimizeModPackage enable setting is not defined in the merge settings.'}
    If ([String]::IsNullOrWhiteSpace($OmpPathSetting)) {Throw 'OptimizeModPackage path is not defined in the merge settings.'}
}

Write-Log 'Merge settings validated successfully.'

#######################################
# Resolve and validate values
#######################################

Write-Log 'Resolving and validating values...'

[IO.FileInfo]$Extractor        = Resolve-MergePath -Path $IniConfig.Tools.Extractor -Type File
[IO.FileInfo]$PackerOld        = Resolve-MergePath -Path $IniConfig.Tools.PackerOld -Type File
[IO.FileInfo]$PackerNew        = Resolve-MergePath -Path $IniConfig.Tools.PackerNew -Type File
[IO.FileInfo]$OmpPath          = Resolve-MergePath -Path $IniConfig.OptimizeModPackage.Path -Type File
[IO.DirectoryInfo]$MergeFolder = Resolve-MergePath -Path $OutputSetting -Type Directory
[IO.DirectoryInfo]$MetaFolder  = Resolve-MergePath -Path $MetaSetting -Type Directory

[Bool]$EnablePacking = [Bool]::Parse($PackSetting)
[Bool]$EnableOmp     = [Bool]::Parse($OmpSetting)

If (-Not $Extractor.Exists)  {Throw "Extractor not found at '$Extractor'."}
If (-Not $PackerOld.Exists)  {Throw "Old Packer not found at '$PackerOld'."}
If (-Not $PackerNew.Exists)  {Throw "New Packer not found at '$PackerNew'."}
If (-Not $OmpPath.Exists)    {If ($EnableOmp) {Throw "Optimize-ModPackage script not found at '$OmpPath'."}}
If (-Not $MetaFolder.Exists) {Throw "Meta directory '$MetaFolder' does not exist."}

Write-Log 'Values resolved and validated successfully.'

#######################################
# Build merge order while allowing package extraction
#######################################

Write-Log 'Building merge order...'

[Collections.Generic.List[Object]]$MergeOrder                      = [Collections.Generic.List[Object]]::New()
[Collections.Generic.SortedDictionary[Int, Object]]$OrderedSources = [Collections.Generic.SortedDictionary[Int, Object]]::New()

ForEach ($Key in $OrderKeys) {
    [Int]$Index            = 0
    [String]$SourceSetting = $IniConfig.MergeOrder.$Key

    If ([String]::IsNullOrWhiteSpace($SourceSetting)) {Throw "Merge order entry '$Key' has an empty path."}
    If (-Not [UInt16]::TryParse($Key, [Ref]$Index))   {Throw "Merge order key '$Key' is invalid. It must be a non-negative integer."}
    If ($OrderedSources.ContainsKey($Index))          {Throw "Duplicate merge order index '$Index'."}

    [String]$SourceFullPath = $SourceSetting.Trim().Trim('"')

    If (-Not [IO.Path]::IsPathRooted($SourceFullPath)) {$SourceFullPath = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, $SourceFullPath))}
    Else                                               {$SourceFullPath = [IO.Path]::GetFullPath($SourceFullPath)}

    [IO.DirectoryInfo]$SourceFolder = [IO.DirectoryInfo]::New($SourceFullPath)
    [IO.FileInfo]$SourcePackage     = $Null

    If ($SourceFullPath.EndsWith('.scs', [StringComparison]::OrdinalIgnoreCase) -And -Not $SourceFolder.Exists) {
        $SourcePackage = [IO.FileInfo]::New($SourceFullPath)
        If (-Not $SourcePackage.Exists) {Throw "Source package '$SourcePackage' does not exist."}

        [String]$ExtractedFolder = [IO.Path]::Combine($PSScriptRoot, [IO.Path]::GetFileNameWithoutExtension($SourcePackage.Name))

        [PSCustomObject]$SourceObject = @{
            Package = $SourcePackage
            Folder  = [IO.DirectoryInfo]::New($ExtractedFolder)
        }
    }
    ElseIf (-Not $SourceFolder.Exists) {
        $SourcePackage = [IO.FileInfo]::New("$SourceFullPath.scs")

        If ($SourcePackage.Exists) {
            [PSCustomObject]$SourceObject = @{
                Package = $SourcePackage
                Folder  = $SourceFolder
            }
        }
        Else {Throw "Source directory '$SourceFolder' and package '$SourcePackage' were not found."}
    }
    Else {[IO.DirectoryInfo]$SourceObject = $SourceFolder}

    $OrderedSources.Add($Index, $SourceObject)

    If ($SourceObject -Is [IO.DirectoryInfo]) {Write-Log "Added source directory '$SourceObject' as position $Index in merge order."}
    Else                                      {Write-Log "Added source directory '$($SourceObject.Folder)' as position $Index in merge order."}
}

ForEach ($Entry in $OrderedSources.GetEnumerator()) {$MergeOrder.Add($Entry.Value)}

Write-Log "Merge order prepared successfully ($($MergeOrder.Count) sources)."

#######################################
# Prepare merge output
#######################################

Write-Log "Preparing merge output..."

If (Test-DirectoryOverlap -First $MergeFolder -Second $MetaFolder) {Throw "Output directory '$MergeFolder' cannot overlap meta directory '$MetaFolder'."}

ForEach ($Source in $MergeOrder) {
    [IO.DirectoryInfo]$SourceCheckFolder = ($Source.Folder, $Source)[$Source -Is [IO.DirectoryInfo]]

    If (Test-DirectoryOverlap -First $SourceCheckFolder -Second $MergeFolder) {Throw "Source directory '$SourceCheckFolder' cannot overlap output directory '$MergeFolder'."}
    If (Test-DirectoryOverlap -First $SourceCheckFolder -Second $MetaFolder)  {Throw "Source directory '$SourceCheckFolder' cannot overlap meta directory '$MetaFolder'."}
}

Clear-MergeDirectory -Directory $MergeFolder
[Collections.Generic.HashSet[String]]$CreatedDirectories = [Collections.Generic.HashSet[String]]::New([StringComparer]::OrdinalIgnoreCase)
[Void]$CreatedDirectories.Add($MergeFolder.FullName.TrimEnd('\', '/'))

Write-Log "Merge output '$MergeFolder' prepared successfully."

#######################################
# Merge sources
#######################################

Write-Log "Starting merge of $($MergeOrder.Count) sources..."

For ($i = 0; $i -lt $MergeOrder.Count; $i++) {
    [Object]$Source                 = $MergeOrder[$i]
    [IO.DirectoryInfo]$SourceFolder = $Null

    If (-Not $Source -Is [IO.DirectoryInfo]) {
        [IO.FileInfo]$SourcePackage = $Source.Package
        $SourceFolder               = $Source.Folder

        If ($SourceFolder.Exists) {Clear-MergeDirectory -Directory $SourceFolder}

        Write-Host "Extracting '$($SourcePackage.Name)'..."
        Write-Log "Extracting package '$($SourcePackage.Name)' to '$SourceFolder'..."
        [String]$PackageFormat = Get-PackageFormat -Path $SourcePackage

        If ($PackageFormat -eq 'PKZip') {
            [Hashtable]$ToolSplat = @{
                Executable = $Extractor
                Arguments  = [String[]]@($SourcePackage, "-d=$SourceFolder", '--deep')
            }

            Invoke-NativeTool @ToolSplat

            Write-Log "Extraction completed successfully."
        }
        ElseIf ($PackageFormat -eq 'SCS') {
            [Hashtable]$ToolSplat = @{
                Executable = $PackerNew
                Arguments  = [String[]]@('extract', $SourcePackage, '-root', $SourceFolder)
            }

            Try {Invoke-NativeTool @ToolSplat}
            Catch {
                Write-Host -ForegroundColor Red "Failed to extract '$($SourcePackage.Name)' using $($PackerNew.Name)."
                Write-Host -ForegroundColor Yellow "Retrying with $($PackerOld.Name)..."
                Write-Log "Retrying extraction of '$($SourcePackage.Name)' with $($PackerOld.Name)..."

                $ToolSplat['Executable'] = $PackerOld

                Invoke-NativeTool @ToolSplat

                Write-Log "Extraction completed successfully."
            }
        }
        Else {Throw "Unknown or unreadable package format in '$($SourcePackage.Name)'."}

        $SourceFolder.Refresh()
        If (-Not $SourceFolder.Exists) {Throw "Extraction did not create source directory '$SourceFolder'."}
    }
    Else {$SourceFolder = $Source}

    Write-Log "Source folder set to '$SourceFolder'."

    If (Test-DirectoryOverlap -First $SourceFolder -Second $MergeFolder) {Throw "Source directory '$SourceFolder' cannot overlap output directory '$MergeFolder'."}
    If (Test-DirectoryOverlap -First $SourceFolder -Second $MetaFolder)  {Throw "Source directory '$SourceFolder' cannot overlap meta directory '$MetaFolder'."}

    Write-Host "Merging: $($SourceFolder.Name)"
    Write-Log "Merging '$SourceFolder'..."

    ForEach ($Item in $SourceFolder.EnumerateFileSystemInfos('*', [IO.SearchOption]::AllDirectories)) {
        If (($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {Continue}

        [String]$RelativePath = [IO.Path]::GetRelativePath($SourceFolder, $Item)

        If ($Item -Is [IO.DirectoryInfo]) {
            [IO.DirectoryInfo]$DestinationPath = [IO.DirectoryInfo]::New([IO.Path]::Combine($MergeFolder, $RelativePath))
            [String]$DestinationKey            = $DestinationPath.FullName.TrimEnd('\', '/')

            If (-Not $CreatedDirectories.Contains($DestinationKey)) {
                Try {
                    [Void][IO.Directory]::CreateDirectory($DestinationPath)
                    [Void]$CreatedDirectories.Add($DestinationKey)

                    Write-Host -ForegroundColor Cyan "   + Dir  : $RelativePath"
                    Write-Log "    Created directory '$DestinationPath'."
                }
                Catch {Throw "Failed to create directory '$DestinationPath': $($_.Exception.Message)"}
            }
            Else {
                Write-Host -ForegroundColor DarkGray "   ~ Dir  : $RelativePath (Already exists)"
                Write-Log "    Skipped Directory '$DestinationPath' (already exists)."
            }
        }
        ElseIf ($Item -Is [IO.FileInfo]) {
            If ($Item.Extension -ieq '.jpg' -Or $Item.Extension -ieq '.txt' -Or $Item.Name -ieq 'manifest.sii') {
                Write-Host -ForegroundColor DarkGray "   ~ File : $RelativePath (Meta file)"
                Write-Log "    Skipping meta file '$RelativePath'."
                Continue
            }

            [IO.FileInfo]$DestinationPath = [IO.FileInfo]::New([IO.Path]::Combine($MergeFolder, $RelativePath))

            [Void]$DestinationPath.Directory.Create()
            $DestinationPath.Refresh()

            Try   {[Void]$Item.CopyTo($DestinationPath, $True)}
            Catch {Throw "Failed to copy '$Item' to '$DestinationPath': $($_.Exception.Message)"}

            If ($DestinationPath.Exists) {
                Write-Host -ForegroundColor Magenta "   ! File : $RelativePath"
                Write-Log "    Overwritten file '$DestinationPath'."
            }
            Else {
                Write-Host -ForegroundColor Green "   + File : $RelativePath"
                Write-Log "    Created file '$DestinationPath'."
            }
        }
    }
    Write-Host ''
    Write-Log "'$SourceFolder' merged successfully.`n"
    
}
Write-Log 'Sources merged successfully.'

#######################################
# Merge meta files
#######################################

Write-Host "Merging: $($MetaFolder.Name)"
Write-Log "Merging meta files from '$MetaFolder'..."

ForEach ($Item in $MetaFolder.EnumerateFileSystemInfos('*', [IO.SearchOption]::AllDirectories)) {
    If (($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {Continue}

    [String]$RelativePath = [IO.Path]::GetRelativePath($MetaFolder, $Item)

    If ($Item -Is [IO.DirectoryInfo]) {
        [IO.DirectoryInfo]$DestinationPath = [IO.DirectoryInfo]::New([IO.Path]::Combine($MergeFolder, $RelativePath))
        [String]$DestinationKey            = $DestinationPath.FullName.TrimEnd('\', '/')

        If (-Not $CreatedDirectories.Contains($DestinationKey)) {
            [Void][IO.Directory]::CreateDirectory($DestinationPath)
            [Void]$CreatedDirectories.Add($DestinationKey)

            Write-Host -ForegroundColor Cyan "   + Dir  : $RelativePath"
            Write-Log "    Created directory '$DestinationPath'."
        }
        Else {
            Write-Host -ForegroundColor DarkGray "   ~ Dir  : $RelativePath (Already exists)"
            Write-Log "    Skipped Directory '$DestinationPath' (already exists)."
        }
    }
    ElseIf ($Item -Is [IO.FileInfo]) {
        [IO.FileInfo]$DestinationPath = [IO.FileInfo]::New([IO.Path]::Combine($MergeFolder, $RelativePath))

        [Void]$DestinationPath.Directory.Create()
        $DestinationPath.Refresh()

        Try   {[Void]$Item.CopyTo($DestinationPath, $True)}
        Catch {Throw "Failed to copy meta file '$Item' to '$DestinationPath': $($_.Exception.Message)"}

        If ($DestinationPath.Exists) {
            Write-Host -ForegroundColor Magenta "   ! File : $RelativePath"
            Write-Log "    Overwritten file '$DestinationPath'."
        }
        Else {
            Write-Host -ForegroundColor Green "   + File : $RelativePath"
            Write-Log "    Created file '$DestinationPath'."
        }
    }
}
Write-Log "Meta files merged successfully."

#######################################
# Optimization
#######################################

If ($EnableOmp) {
    Write-Host "`nOptimizing merged files..."
    Write-Log "Importing optimization script for '$MergeFolder'..."

    . $OmpPath

    Write-Log "Script imported successfully."
    Write-Log "Executing 'Optimize-ModPackage -Path $MergeFolder -ScrubComments'..."

    [Management.Automation.ActionPreference]$_ProgressPreference = $ProgressPreference

    [IO.File]::AppendAllText($LogFile, "`n--- START Optimize-ModPackage output ---`n")

    # Optimize-ModPackage output redirection:
    # Streams 1, 4, 5 and 6 (Success, Verbose, Debug and Information) are all redirected to $Null.
    # If logging is enabled, only streams 2 and 3 (Error and Warning) are captured and redirected to the log.
    # If logging is disabled, all streams are redirected to $Null.
    # Stream 7 (Progress) is suppressed by setting $ProgressPreference to 'SilentlyContinue'.
    $ProgressPreference = 'SilentlyContinue'

    If ($LogEnabled) {$(Optimize-ModPackage -Path $MergeFolder -ScrubComments > $Null) 2>&1 3>&1 4>$Null 5>$Null 6>$Null >> $LogFile}
    Else             {Optimize-ModPackage -Path $MergeFolder -ScrubComments *>$Null}

    $ProgressPreference = $_ProgressPreference

    [IO.File]::AppendAllText($LogFile, "`n--- END Optimize-ModPackage output ---`n")

    Write-Log 'Optimize-ModPackage executed successfully.'
}
Else {Write-Log 'Optimization skipped.'}

#######################################
# Pack merged files
#######################################

If ($EnablePacking) {
    Write-Host "`nPacking..."
    Write-Log "Packing '$MergeFolder'..."

    [IO.FileInfo]$MergedPackage = [IO.FileInfo]::New("$($MergeFolder.FullName.TrimEnd('\', '/')).scs")
    If ($MergedPackage.Exists) {[IO.File]::Delete($MergedPackage)}

    Write-Host "   Creating package: $($MergedPackage.Name)"
    Write-Log "    Package name: '$MergedPackage'"

    [Hashtable]$ToolSplat = @{
        Executable = $PackerNew
        Arguments  = @('create', $MergedPackage, '-root', $MergeFolder)
    }

    Write-Log "    Invoking: $($ToolSplat['Executable']) $($ToolSplat['Arguments'] -Join ' ')"

    Try {Invoke-NativeTool @ToolSplat}
    Catch {
        Write-Host -ForegroundColor Red "   Failed to pack '$($MergedPackage.Name)' using $($PackerNew.Name)."
        Write-Host -ForegroundColor Yellow "   Retrying with $($PackerOld.Name)..."
        Write-Log "    Failed to pack '$($MergedPackage.Name)' using $($PackerNew.Name). Retrying with $($PackerOld.Name)..."

        $ToolSplat['Executable'] = $PackerOld

        Write-Log "    Invoking: $($ToolSplat['Executable']) $($ToolSplat['Arguments'] -Join ' ')"
        Invoke-NativeTool @ToolSplat
    }

    $MergedPackage.Refresh()
    If (-Not $MergedPackage.Exists -Or $MergedPackage.Length -le 0) {Throw "Packing did not create a valid package at '$MergedPackage'."}

    Write-Host -ForegroundColor Green '   Success.'
    Write-Log "Packing completed: '$MergeFolder' > '$MergedPackage'."
}

Write-Host -ForegroundColor Green 'Done!'
Write-Log "Merge-ModPackage completed successfully."

If ([Environment]::UserInteractive) {Try {[Void][Console]::ReadKey($True)} Catch {}}
