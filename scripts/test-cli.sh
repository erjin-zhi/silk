#!/bin/zsh
# 在登录会话中从任意工作目录验证已打包的应用。
set -euo pipefail
app="${1:-build.nosync/Silk.app}"
app="${app:A}"
tmp=$(mktemp -d -t silk-cli)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
ln -s "$app/Contents/Resources/bin/silk" silk
test -s "$app/Contents/Resources/skills/silk/SKILL.md"
./silk --version | grep -F "Silk $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist") ("
./silk templates --json > templates.json
plutil -extract 0.name raw templates.json > name.txt
template=$(cat name.txt)
test -n "$template"
cat > '周报 1.md' <<'MD'
# Silk Report

| 项目 | 金额 | 增幅 |
| --- | ---: | ---: |
| 本周 | 4,101.09 元 | −12.35% |
MD
expect_status() {
  local actual=0 expected=$1
  shift
  ./silk "$@" >stdout.txt 2>stderr.txt || actual=$?
  if [[ $actual != $expected ]]; then
    cat stdout.txt stderr.txt >&2
    echo "$* returned $actual, expected $expected" >&2
    exit 1
  fi
}
./silk check '周报 1.md' --template "$template"
./silk preview '周报 1.md' --template "$template" -o preview.png
sips -g pixelWidth preview.png | grep 'pixelWidth: 360'
for ext in png jpg jpeg pdf html docx; do
  ./silk export '周报 1.md' -o "report.$ext" | grep -F "report.$ext"
  test -s "report.$ext"
done
file report.png | grep 'PNG image'
file report.jpg report.jpeg | grep 'JPEG image'
file report.pdf | grep 'PDF document'
grep -q 'Silk Report' report.html
unzip -tq report.docx
unzip -p report.docx word/document.xml | grep 'Silk Report' >/dev/null
expect_status 1 export '周报 1.md' -o report.html
expect_status 2 export '周报 1.md' -o invalid.docx --template "$template"
expect_status 2 preview '周报 1.md' -o invalid.pdf
expect_status 2 check '周报 1.md' --template 'no-such-template-000'
expect_status 2 check '周报 1.md' --force
expect_status 2 unknown
expect_status 1 export report.html -o report.html --force
printf '# From stdin\n' | ./silk export --stdin -o report.html --force
grep -q 'From stdin' report.html
printf '%0300d\n' 1 > wide.md
expect_status 3 check wide.md
grep -Eq '数字断行|横向溢出' stdout.txt
echo "Silk CLI tests passed"
