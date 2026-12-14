#Requires -Version 7.4
Set-StrictMode -Version Latest
# Ort des geprueften Plugins (#308). Die Tests liegen ausserhalb von plugins/kagents und laden diese Datei in BeforeAll.
# Wirft, wenn dort nicht das Plugin liegt: ein falscher Pfad darf keinen Test still ueberspringen. Gleichnamige Ordner
# gibt es auch unter tests/kagents, deshalb nie mit '..' auf hooks oder tools verweisen.
$script:KAgentsPlugin = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..' '..' 'plugins' 'kagents'))
foreach ($file in '.claude-plugin/plugin.json', 'hooks/hooks.json', 'hooks/pre_tool_use.ps1', 'tools/Install-Hooks.ps1', 'tools/releaseflow/Get-ReleaseTrain.ps1') {
    if (-not (Test-Path -LiteralPath (Join-Path $script:KAgentsPlugin $file) -PathType Leaf)) { throw "Plugin-Datei nicht gefunden: $(Join-Path $script:KAgentsPlugin $file)" }
}
