if ($IsWindows) {
    $src = Join-Path $Env:USERPROFILE '.config\lathe\settings.json'
    $dst = Join-Path $Env:APPDATA 'Lathe\settings.json'
    if (-Not (Test-Path $dst)) {
        New-Item -ItemType SymbolicLink -Path $dst -Value $src
    }
}