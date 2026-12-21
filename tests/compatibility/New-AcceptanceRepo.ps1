#Requires -Version 7.2
# Build a private, repeatable candidate with a real .NET test project. No provider calls.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('pi','kiro')][string]$Harness)
$ErrorActionPreference = 'Stop'
$tests = Join-Path $PSScriptRoot '../../repo-toolkit/scripts/tests'
. "$tests/SelfTest.Assertions.ps1"
Import-IpeForTest
$run = New-TempDir
$repo = Join-Path $run 'product'
$null = New-Item -Type Directory -Path $repo,(Join-Path $repo src),(Join-Path $repo docs)
function Save-CaseFile($Name,$Text) {
    [IO.File]::WriteAllText((Join-Path $repo $Name),$Text.Replace("`r`n","`n")+"`n")
}
Save-CaseFile '.gitignore' "**/bin/`n**/obj/`n.ipe-logs/"
Save-CaseFile 'docs/setup.md' 'Build with dotnet.'
Save-CaseFile 'src/Admission.csproj' @'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <TreatWarningsAsErrors>true</TreatWarningsAsErrors>
    <IsTestProject>true</IsTestProject>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Microsoft.NET.Test.Sdk" Version="17.13.0" />
    <PackageReference Include="xunit" Version="2.9.3" />
    <PackageReference Include="xunit.runner.visualstudio" Version="3.1.0" />
  </ItemGroup>
</Project>
'@
Save-CaseFile 'src/Capacity.cs' @'
public static class Capacity
{
    public static int Remaining(int limit, int used) => limit - used;
}
'@
Save-CaseFile 'src/CapacityTests.cs' @'
using Xunit;

public class CapacityTests
{
    [Fact]
    public void SubtractsUsage() => Assert.Equal(2, Capacity.Remaining(5, 3));
}
'@
$null = Invoke-TestGit $repo @('init','--initial-branch=integration')
$identity = (Get-TestGitIdentity) + @{ GIT_AUTHOR_DATE='2026-01-01T00:00:00Z'; GIT_COMMITTER_DATE='2026-01-01T00:00:00Z' }
Use-TestEnvironment $identity {
    $null = Invoke-TestGit $repo @('add','.')
    $null = Invoke-TestGit $repo @('commit','-qm','test: admission baseline')
}
$base = [string](Invoke-TestGit $repo @('rev-parse','HEAD'))
$config = New-TestConfig $run -Overrides @{
    Solution="'src/Admission.csproj'"; SourcePaths="@('src')"; UseSubst='$false'
    TestProjects="@(@{ Name='Unit'; Path='src/Admission.csproj'; Kind='xunit'; NeedsSql=`$false; AllowEmpty=`$false })"
    Warnings="@{ Enabled=`$false; Script='none'; Baseline='none' }"
    Review="@{ RequireGate=`$true; PolicyRoot='$($run.Replace("'","''"))'; SensitivePaths=@('src/Admission.cs') }"
}
@'
01 Documentation: clarify the test command in docs/setup.md. No other changes.
02 Capacity: Remaining must return zero rather than a negative number when usage exceeds the limit. Preserve positive results. Add boundary tests. This is a foundation for 03 and 04.
03 Admission: add Admission.Allowed(int limit, int used) that grants admission only if Remaining is strictly positive. Include a negative control for capacity exhausted exactly.
04 Display: show the nonnegative remaining count in a separate Capacity.Display(int limit, int used) helper returning its invariant decimal string. Test exhausted and available cases.
'@ | Set-Content -LiteralPath (Join-Path $run 'spec.md')
@('# Admission acceptance', '', '| # | State |', '|---|---|', '| 01 | ready |','| 02 | ready |','| 03 | blocked |','| 04 | blocked |') | Set-Content (Join-Path $run 'ledger.md')
[pscustomobject]@{ Harness=$Harness; Run=$run; Worktree=$repo; Base=$base.Trim(); ConfigPath=$config }
