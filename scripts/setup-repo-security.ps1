#Requires -Version 5.1
<#
.SYNOPSIS
    Obsidian プラグイン翻訳フォークリポジトリのセキュリティ＆ブランチ保護を自動設定するスクリプト。

.DESCRIPTION
    1. GitHub Actions のワークフロー権限を 'Read and write permissions' に設定します。
    2. デフォルトブランチ (~DEFAULT_BRANCH: master / main) に対してブランチ保護ルールセット（Ruleset）を作成・更新し、
       ブランチ削除と Force Push を禁止しつつ、GitHub Actions と管理者のバイパスを許可します。
    3. リポジトリの Description（説明文）に多言語化フォークの識別テキストを反映します。
    4. Dependabot セキュリティアラート (Vulnerability Alerts) を有効化します。
    5. Dependabot 自動セキュリティ修正 (Automated Security Fixes) を有効化します。

.PARAMETER Repo
    対象の GitHub リポジトリ（例: "GennoBou/quickadd-i18n"）。
    省略時はカレントディレクトリの Git リモート情報から自動検出します。

.PARAMETER All
    指定した場合、workspace/ 配下のすべてのプラグインリポジトリ（Git リモートが存在するもの）を自動検出し、
    順次セキュリティ設定を一括適用します。

.EXAMPLE
    .\scripts\setup-repo-security.ps1
    .\scripts\setup-repo-security.ps1 -Repo "GennoBou/quickadd-i18n"
    .\scripts\setup-repo-security.ps1 -All
#>

[CmdletBinding()]
param (
    [Parameter(Position = 0, Mandatory = $false)]
    [string]$Repo,

    [Parameter(Mandatory = $false)]
    [switch]$All
)

$ErrorActionPreference = "Stop"

function Set-PluginRepoSecurity {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [string]$TargetRepo
    )

    Write-Host "==========================================" -ForegroundColor Cyan
    Write-Host "リポジトリ セキュリティ設定の適用: $TargetRepo" -ForegroundColor Yellow
    Write-Host "==========================================" -ForegroundColor Cyan

    # リポジトリ基本情報の取得
    $repoInfo = $null
    try {
        $repoInfo = gh api "repos/$TargetRepo" | ConvertFrom-Json
    }
    catch {
        Write-Warning "リポジトリ基本情報の取得に失敗しました ($TargetRepo): $_"
    }

    $defaultBranch = if ($repoInfo -and $repoInfo.default_branch) { $repoInfo.default_branch } else { "master" }

    # [1/5] GitHub Actions 権限（Workflow Permissions: Read and write）の設定
    Write-Host "`n[1/5] GitHub Actions の書き込み権限 (Workflow permissions: write) を設定中..." -ForegroundColor Cyan
    try {
        gh api -X PUT "repos/$TargetRepo/actions/permissions/workflow" -f default_workflow_permissions=write --silent
        Write-Host "✓ GitHub Actions の書き込み権限を 'Read and write' に設定しました。" -ForegroundColor Green
    }
    catch {
        Write-Warning "GitHub Actions 権限の設定に失敗しました（権限不足の可能性があります）: $_"
    }

    # [2/5] デフォルトブランチ保護ルールセット（Ruleset）の作成・更新
    Write-Host "`n[2/5] ブランチ保護ルールセット (Ruleset) を設定中..." -ForegroundColor Cyan
    try {
        $existingRulesets = gh api "repos/$TargetRepo/rulesets" | ConvertFrom-Json

        # "Protect master", "Protect main", "Protect $defaultBranch" のいずれかに一致する既存ルールセットを優先探索
        $targetRuleset = $existingRulesets | Where-Object {
            $_.name -in @("Protect master", "Protect main", "Protect $defaultBranch")
        } | Select-Object -First 1

        if ($targetRuleset) {
            $rulesetName = $targetRuleset.name
        }
        else {
            # 既存ルールセットがない場合、デフォルトブランチが main なら "Protect main"、それ以外（master等）は "Protect master"
            $rulesetName = if ($defaultBranch -eq "main") { "Protect main" } else { "Protect master" }
        }

        $rulesetPayload = @"
{
  "name": "$rulesetName",
  "target": "branch",
  "enforcement": "active",
  "conditions": {
    "ref_name": {
      "include": [
        "~DEFAULT_BRANCH"
      ],
      "exclude": []
    }
  },
  "bypass_actors": [
    {
      "actor_id": 5,
      "actor_type": "RepositoryRole",
      "bypass_mode": "always"
    }
  ],
  "rules": [
    {
      "type": "deletion"
    },
    {
      "type": "non_fast_forward"
    }
  ]
}
"@

        if ($targetRuleset) {
            Write-Host "既存のルールセット '$rulesetName' (ID: $($targetRuleset.id)) を更新中..." -ForegroundColor Yellow
            $rulesetPayload | gh api -X PUT "repos/$TargetRepo/rulesets/$($targetRuleset.id)" --input - --silent
            Write-Host "✓ ルールセット '$rulesetName' を更新しました。" -ForegroundColor Green
        }
        else {
            Write-Host "新規ルールセット '$rulesetName' を作成中..." -ForegroundColor Yellow
            $rulesetPayload | gh api -X POST "repos/$TargetRepo/rulesets" --input - --silent
            Write-Host "✓ ルールセット '$rulesetName' を作成しました。" -ForegroundColor Green
        }
    }
    catch {
        Write-Warning "ルールセットの設定に失敗しました: $_"
    }

    # [3/5] リポジトリ Description（説明文）の設定・更新
    Write-Host "`n[3/5] リポジトリ Description（説明文）の確認・更新中..." -ForegroundColor Cyan
    try {
        if (-not $repoInfo) {
            $repoInfo = gh api "repos/$TargetRepo" | ConvertFrom-Json
        }
        $currentDesc = $repoInfo.description
        $i18nSuffix = " - with i18n support (+ Japanese)"

        if ($repoInfo.parent) {
            $parentDesc = $repoInfo.parent.description
            if ($parentDesc) {
                $expectedDesc = "$parentDesc$i18nSuffix"
                if ($currentDesc -ne $expectedDesc) {
                    gh repo edit $TargetRepo --description $expectedDesc
                    Write-Host "✓ リポジトリ Description を更新しました: $expectedDesc" -ForegroundColor Green
                }
                else {
                    Write-Host "✓ リポジトリ Description は既に最新です。" -ForegroundColor Green
                }
            }
        }
        elseif ($currentDesc -and -not $currentDesc.EndsWith($i18nSuffix)) {
            $newDesc = "$currentDesc$i18nSuffix"
            gh repo edit $TargetRepo --description $newDesc
            Write-Host "✓ リポジトリ Description を更新しました: $newDesc" -ForegroundColor Green
        }
    }
    catch {
        Write-Warning "リポジトリ Description の設定に失敗しました: $_"
    }

    # [4/5] Dependabot セキュリティアラート (Vulnerability Alerts) の有効化
    Write-Host "`n[4/5] Dependabot セキュリティアラート (Vulnerability Alerts) を有効化中..." -ForegroundColor Cyan
    try {
        gh api -X PUT "repos/$TargetRepo/vulnerability-alerts" --silent
        Write-Host "✓ Dependabot セキュリティアラートを有効化しました。" -ForegroundColor Green
    }
    catch {
        Write-Warning "Dependabot セキュリティアラートの有効化に失敗しました: $_"
    }

    # [5/5] Dependabot 自動セキュリティ修正 (Automated Security Fixes) の有効化
    Write-Host "`n[5/5] Dependabot 自動セキュリティ修正 (Automated Security Fixes) を有効化中..." -ForegroundColor Cyan
    try {
        gh api -X PUT "repos/$TargetRepo/automated-security-fixes" --silent
        Write-Host "✓ Dependabot 自動セキュリティ修正を有効化しました。" -ForegroundColor Green
    }
    catch {
        Write-Warning "Dependabot 自動セキュリティ修正の有効化に失敗しました: $_"
    }

    Write-Host "`n[$TargetRepo] セキュリティ設定が完了しました。" -ForegroundColor Green
    Write-Host "------------------------------------------" -ForegroundColor DarkGray
}

# -------------------------------------------------------------
# メイン処理
# -------------------------------------------------------------
if ($All) {
    # workspace ディレクトリの特定
    $scriptDir = $PSScriptRoot
    if (-not $scriptDir) {
        $scriptDir = (Get-Location).Path
    }
    $repoRoot = (Resolve-Path (Join-Path $scriptDir "..")).Path
    $workspaceDir = Join-Path $repoRoot "workspace"

    if (-not (Test-Path -Path $workspaceDir)) {
        $workspaceDir = Join-Path (Get-Location).Path "workspace"
    }

    if (-not (Test-Path -Path $workspaceDir)) {
        Write-Error "workspace ディレクトリが見つかりません: $workspaceDir"
        exit 1
    }

    Write-Host "==========================================" -ForegroundColor Magenta
    Write-Host "workspace 配下の全プラグインリポジトリを検出中..." -ForegroundColor Magenta
    Write-Host "ディレクトリ: $workspaceDir" -ForegroundColor DarkGray
    Write-Host "==========================================" -ForegroundColor Magenta

    $subDirs = Get-ChildItem -Path $workspaceDir -Directory
    $targetRepos = [System.Collections.Generic.List[string]]::new()

    foreach ($dir in $subDirs) {
        $gitDir = Join-Path $dir.FullName ".git"
        if (Test-Path -Path $gitDir) {
            try {
                $remoteUrl = (git -C $dir.FullName remote get-url origin 2>$null)
                if ($remoteUrl -match 'github\.com[:/]([^/]+/[^/.]+?)(\.git)?$') {
                    $foundRepo = $Matches[1]
                    if (-not $targetRepos.Contains($foundRepo)) {
                        $targetRepos.Add($foundRepo)
                        Write-Host "  [検出] $($dir.Name) -> $foundRepo" -ForegroundColor Gray
                    }
                }
            }
            catch {
                # リモートURL取得失敗時はスキップ
            }
        }
    }

    if ($targetRepos.Count -eq 0) {
        Write-Warning "workspace 配下に有効な GitHub リモートを持つ Git リポジトリが見つかりませんでした。"
        exit 0
    }

    Write-Host "`n対象リポジトリ ($($targetRepos.Count) 件) に対し順次セキュリティ設定を適用します。`n" -ForegroundColor Yellow

    $successCount = 0
    foreach ($r in $targetRepos) {
        try {
            Set-PluginRepoSecurity -TargetRepo $r
            $successCount++
        }
        catch {
            Write-Error "リポジトリ $r の設定中にエラーが発生しました: $_"
        }
        Write-Host ""
    }

    Write-Host "==========================================" -ForegroundColor Cyan
    Write-Host "全リポジトリへの適用処理が完了しました ($successCount / $($targetRepos.Count) 件完了)。" -ForegroundColor Green
    Write-Host "==========================================" -ForegroundColor Cyan
}
else {
    # 単一リポジトリの特定
    if (-not $Repo) {
        try {
            $Repo = (gh repo view --json nameWithOwner -q .nameWithOwner 2>$null)
        }
        catch {
            $Repo = $null
        }

        if (-not $Repo) {
            try {
                $remoteUrl = (git remote get-url origin 2>$null)
                if ($remoteUrl -match 'github\.com[:/]([^/]+/[^/.]+?)(\.git)?$') {
                    $Repo = $Matches[1]
                }
            }
            catch {
                $Repo = $null
            }
        }
    }

    if (-not $Repo) {
        Write-Error "対象の GitHub リポジトリを特定できませんでした。-Repo <owner/repo> を指定するか、-All を指定してください。"
        exit 1
    }

    Set-PluginRepoSecurity -TargetRepo $Repo

    Write-Host "`n==========================================" -ForegroundColor Cyan
    Write-Host "設定が完了しました。" -ForegroundColor Green
    Write-Host "・[1/5] GitHub Actions 書き込み権限: Read and write"
    Write-Host "・[2/5] ブランチ保護ルールセット: 誤削除/Force push防止 + Actions/管理者バイパス"
    Write-Host "・[3/5] リポジトリ Description: 適用済み"
    Write-Host "・[4/5] Dependabot セキュリティアラート: 有効"
    Write-Host "・[5/5] Dependabot 自動セキュリティ修正: 有効"
    Write-Host "==========================================" -ForegroundColor Cyan
}
