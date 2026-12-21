#Requires -Version 7.2
# Entrypoint in the hash-checked Windows copy. Only a successful leg returns a receipt.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'Expected a Windows guest' }
$module = Import-Module (Join-Path $PSScriptRoot 'ipe.psm1') -DisableNameChecking -PassThru
& $module {
    . (Join-Path $script:ModuleRoot 'LocalWorkflow.ps1')
    Invoke-IpeWorkflowLeg $script:ModuleRoot
} | ConvertTo-Json -Depth 6 -Compress
