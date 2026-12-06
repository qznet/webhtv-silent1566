#!/usr/bin/env bash
# 首页 SMB 局域网按钮守卫：确保 leanback 首页的「局域网」按钮定制未被上游合并覆盖。
#
# 背景：weekly-sync-release.yml 用 -X theirs 合并上游，上游若重构 HomeButton / Func /
# HomeActivity / strings.xml，可能把我们的 id=10 首页 SMB 按钮整段冲掉。本脚本在每次
# release 前运行：
#   1) 检测 6 处关键标记；
#   2) 若齐全（可能是我们自己加的，也可能是上游已加入同类改动）→ 跳过，绝不重复应用；
#   3) 若缺失 → 按精确锚点幂等补回（已存在的片段不会二次插入）；
#   4) 复检。
#
# 「除非上游有同样的改动」的实现：上游若自己加了同样的首页 SMB 按钮，6 处标记自然齐全，
# 脚本直接 exit 0 跳过；不会叠加第二个按钮，也不会覆盖上游的实现。
#
# 用法： bash scripts/ensure_home_smb_button.sh
# 可选： ROOT=<仓库根> bash scripts/ensure_home_smb_button.sh   （便于本地在副本上测试）
# 退出码：0 = 定制完好（或已成功修复）；非 0 = 修复失败，需人工介入。
set -euo pipefail

ROOT="${ROOT:-.}"
HB="$ROOT/app/src/leanback/java/com/fongmi/android/tv/bean/HomeButton.java"
FN="$ROOT/app/src/leanback/java/com/fongmi/android/tv/bean/Func.java"
HA="$ROOT/app/src/leanback/java/com/fongmi/android/tv/ui/activity/HomeActivity.java"
SV="$ROOT/app/src/leanback/res/values/strings.xml"
SCN="$ROOT/app/src/leanback/res/values-zh-rCN/strings.xml"
STW="$ROOT/app/src/leanback/res/values-zh-rTW/strings.xml"

fail() {
  echo "::error title=首页SMB按钮定制缺失::$1"
  exit 1
}

for f in "$HB" "$FN" "$HA" "$SV" "$SCN" "$STW"; do
  [ -f "$f" ] || fail "缺少 $f"
done

need_fix=0
check() {
  if grep -Fq "$1" "$2"; then
    echo "OK   $3"
  else
    echo "WARN $3 缺失，尝试重新应用"
    need_fix=1
  fi
}

check 'new HomeButton(10, R.string.home_smb)' "$HB" 'HomeButton: 注册 id=10 按钮'
check 'R.string.home_smb && !Setting.isSmbBrowserEnabled()' "$HB" 'HomeButton: 跟随 SMB 开关显示'
check 'ids.add("10")' "$HB" 'HomeButton: 默认勾选 id=10'
check 'resId == R.string.home_smb) this.drawable = R.drawable.ic_folder' "$FN" 'Func: 文件夹图标'
check 'item.getResId() == R.string.home_smb) openSmbBrowser()' "$HA" 'HomeActivity: 点击分发'
check 'SmbBrowserActivity.start(this)' "$HA" 'HomeActivity: 启动 SmbBrowserActivity'
check '<string name="home_smb">' "$SV" 'strings(默认): home_smb'
check '<string name="home_smb">' "$SCN" 'strings(zh-CN): home_smb'
check '<string name="home_smb">' "$STW" 'strings(zh-TW): home_smb'

if [ "$need_fix" -eq 0 ]; then
  echo "首页 SMB 按钮定制完好（上游若已含同样改动则自动跳过，不重复应用）。"
  exit 0
fi

echo "开始重新应用首页 SMB 按钮补丁..."

python3 - "$HB" "$FN" "$HA" "$SV" "$SCN" "$STW" <<'PY'
import sys

hb, fn, ha, sv, scn, stw = sys.argv[1:7]

def patch(path, edits):
    """edits: list of (marker, anchor, insertion).
    若 marker 已存在 → 跳过；否则在 anchor 后插入 insertion；anchor 找不到 → 退出 3。
    保留原文件的换行风格（CRLF/LF）。"""
    raw = open(path, encoding="utf-8", newline="").read()
    nl = "\r\n" if "\r\n" in raw else "\n"
    s = raw.replace("\r\n", "\n")
    orig = s
    for marker, anchor, insertion in edits:
        if marker in s:
            print(f"  skip (already present): {marker[:52]}")
            continue
        if anchor not in s:
            print(f"  ERROR: anchor not found in {path}: {anchor[:60]!r}")
            sys.exit(3)
        s = s.replace(anchor, anchor + insertion, 1)
        print(f"  patched: {marker[:52]}")
    if s != orig:
        open(path, "w", encoding="utf-8", newline="").write(s.replace("\n", nl))
        print(f"  updated: {path.split('/')[-1]}")

# 1. HomeButton.java：注册 / 开关过滤 / 默认勾选
patch(hb, [
    ("new HomeButton(10, R.string.home_smb)",
     "        buttons.add(new HomeButton(9, R.string.home_custom_csp));\n",
     "        buttons.add(new HomeButton(10, R.string.home_smb));\n"),
    ("R.string.home_smb && !Setting.isSmbBrowserEnabled()",
     "            if (button.getResId() == R.string.home_following && !FollowingSettings.isEnabled()) continue;\n",
     "            if (button.getResId() == R.string.home_smb && !Setting.isSmbBrowserEnabled()) continue;\n"),
    ('ids.add("10")',
     "        ids.add(\"7\");\n",
     "        // SMB 局域网浏览（id 10）默认勾选，是否显示由 getVisibleButtons() 跟随增强功能里的 SMB 开关。\n"
     "        ids.add(\"10\");\n"),
])

# 2. Func.java：图标
patch(fn, [
    ("resId == R.string.home_smb)",
     "        else if (resId == R.string.home_custom_csp) this.drawable = R.drawable.ic_site_config;\n",
     "        else if (resId == R.string.home_smb) this.drawable = R.drawable.ic_folder;\n"),
])

# 3. HomeActivity.java：点击分发 + openSmbBrowser() 方法
ha_anchor = (
    "        else if (item.getResId() == R.string.home_custom_csp) openCustomCsp();\n"
    "    }\n"
)
ha_insert = (
    "        else if (item.getResId() == R.string.home_smb) openSmbBrowser();\n"
    "    }\n"
    "\n"
    "    private void openSmbBrowser() {\n"
    "        if (!Setting.isSmbBrowserEnabled()) {\n"
    "            Notify.show(R.string.smb_browser_need_enable);\n"
    "            return;\n"
    "        }\n"
    "        SmbBrowserActivity.start(this);\n"
    "    }\n"
)
patch(ha, [
    ("item.getResId() == R.string.home_smb) openSmbBrowser()", ha_anchor, ha_insert),
])

# 4. 三语字符串
for path, name, value, setting_line in [
    (sv,  "home_smb", "SMB",    "    <string name=\"home_setting\">Setting</string>\n"),
    (scn, "home_smb", "局域网", "    <string name=\"home_setting\">设置</string>\n"),
    (stw, "home_smb", "區域網路", "    <string name=\"home_setting\">設定</string>\n"),
]:
    patch(path, [
        (f'<string name="{name}">', setting_line,
         f'    <string name="{name}">{value}</string>\n'),
    ])
PY

# ---- 复检 ----
echo "复检..."
rc=0
verify() {
  if grep -Fq "$1" "$2"; then
    echo "  OK $3"
  else
    echo "::error title=补丁复检失败::$3"; rc=1
  fi
}
verify 'new HomeButton(10, R.string.home_smb)' "$HB" 'HomeButton 注册 id=10'
verify 'R.string.home_smb && !Setting.isSmbBrowserEnabled()' "$HB" 'HomeButton 开关过滤'
verify 'ids.add("10")' "$HB" 'HomeButton 默认勾选'
verify 'resId == R.string.home_smb) this.drawable = R.drawable.ic_folder' "$FN" 'Func 图标'
verify 'item.getResId() == R.string.home_smb) openSmbBrowser()' "$HA" 'HomeActivity 分发'
verify 'SmbBrowserActivity.start(this)' "$HA" 'HomeActivity 启动浏览器'
for f in "$SV" "$SCN" "$STW"; do verify '<string name="home_smb">' "$f" "字符串 $(basename "$(dirname "$f")")"; done
[ "$rc" -eq 0 ] && echo "首页 SMB 按钮定制已修复并复检通过。"
exit $rc
