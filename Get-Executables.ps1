Function Get-FileFromZip {
    Param (
        [Parameter(Mandatory)]
        [IO.FileInfo]$ZipFile,

        [Parameter(Mandatory)]
        [IO.FileInfo]$Executable,

        [Parameter(Mandatory)]
        [String]$OutFileName
    )
    [IO.Compression.ZipArchive]$Zip = [IO.Compression.ZipFile]::OpenRead($ZipFile)
    Try {
        [IO.Compression.ZipArchiveEntry]$Entry = $Zip.GetEntry($Executable.Name)
        If ($Entry) {
            [IO.FileInfo]$OutExe = [IO.Path]::Combine($PSScriptRoot, $OutFileName)
            [IO.Compression.ZipFileExtensions]::ExtractToFile($Entry, $OutExe, $True)
            Write-Host "Extracted $Executable to $OutExe"
        }
    }
    Finally {
        $Zip.Dispose()
        [IO.File]::Delete($ZipFile)
    }
}

####################### Latest Extractor
[Uri]$Repo                      = 'https://api.github.com/repos/sk-zk/Extractor/releases/latest'
[Regex]$FilePattern             = [Regex]::New('extractor[\d\-]+win-x64\.zip')
[IO.DirectoryInfo]$DownloadPath = $PSScriptRoot

$Release = Invoke-RestMethod -Uri $Repo
$Asset   = $Release.assets | Where-Object {$FilePattern.IsMatch($_.name)} | Select-Object -First 1

If ($Asset) {
    [IO.FileInfo]$OutFile = [IO.Path]::Combine($DownloadPath, $Asset.name)
    Invoke-WebRequest -Uri $Asset.browser_download_url -OutFile $OutFile
    Write-Host "Downloaded $($Asset.name) to $OutFile"

    Get-FileFromZip -ZipFile $OutFile -Executable 'extractor.exe' -OutFileName 'extractor.exe'
}
Else {Write-Host "No matching asset found for pattern $FilePattern"}
#######################

####################### Latest SCS Packer
[Uri]$DownloadUrl               = 'https://download.eurotrucksimulator2.com/scs_packer_1_55.zip'
[IO.DirectoryInfo]$DownloadPath = $PSScriptRoot
[IO.FileInfo]$OutFile           = [IO.Path]::Combine($DownloadPath, [IO.Path]::GetFileName($DownloadUrl))

Invoke-WebRequest -Uri $DownloadUrl -OutFile $OutFile
Write-Host "Downloaded $DownloadUrl to $OutFile"

Get-FileFromZip -ZipFile $OutFile -Executable 'scs_packer.exe' -OutFileName 'scs_packer_new.exe'
#######################

####################### Old SCS Packer
[Uri]$DownloadUrl               = 'https://download.eurotrucksimulator2.com/scs_packer_1_50.zip'
[IO.DirectoryInfo]$DownloadPath = $PSScriptRoot
[IO.FileInfo]$OutFile           = [IO.Path]::Combine($DownloadPath, [IO.Path]::GetFileName($DownloadUrl))

Invoke-WebRequest -Uri $DownloadUrl -OutFile $OutFile
Write-Host "Downloaded $DownloadUrl to $OutFile"

Get-FileFromZip -ZipFile $OutFile -Executable 'scs_packer.exe' -OutFileName 'scs_packer_old.exe'
#######################
