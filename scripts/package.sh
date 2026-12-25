#!/bin/bash
# 把 xcodebuild 产出的 .app 打成越狱机能直接装的 deb（rootless，装到 /var/jb/Applications）
# 用法：scripts/package.sh [版本号]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-0.1.0}"
APP="$ROOT/build/Build/Products/Release-iphoneos/YiKouDai.app"
APP_ID="com.laoda.yikoudai"
ENT="$ROOT/app/YiKouDai/YiKouDai.entitlements"
OUT="$ROOT/out"
PKG="$ROOT/build/pkg"

if [ ! -d "$APP" ]; then
  echo "找不到 $APP，先用 xcodebuild 编出 Release 包" >&2
  exit 1
fi
if [ ! -f "$ENT" ]; then
  echo "找不到 $ENT，先在 app 目录跑 xcodegen generate" >&2
  exit 1
fi

echo "== 伪签名 =="
# 去掉 SPM 带进来的空壳 onnxruntime.framework（ORT 静态代码已在主程序里，此框架没有加载）
rm -rf "$APP/Frameworks/onnxruntime.framework"
ldid -S"$ENT" "$APP/YiKouDai"
# 内嵌动态框架（llama.cpp）也要伪签名，否则越狱机启动会因未签名框架闪退
if [ -d "$APP/Frameworks" ]; then
  for fw in "$APP/Frameworks"/*.framework; do
    [ -d "$fw" ] || continue
    FW_BIN="$(basename "$fw" .framework)"
    if [ -f "$fw/Info.plist" ]; then
      PL_BIN="$(plutil -extract CFBundleExecutable raw -o - "$fw/Info.plist" 2>/dev/null || true)"
      [ -n "$PL_BIN" ] && FW_BIN="$PL_BIN"
    fi
    if [ -f "$fw/$FW_BIN" ]; then
      chmod 0755 "$fw/$FW_BIN"
      ldid -S "$fw/$FW_BIN"
    fi
  done
fi

echo "== 组装 deb =="
rm -rf "$PKG"
mkdir -p "$PKG/DEBIAN" "$PKG/var/jb/Applications" "$OUT"
cp -R "$APP" "$PKG/var/jb/Applications/YiKouDai.app"
chmod 0755 "$PKG/var/jb/Applications/YiKouDai.app/YiKouDai"
find "$PKG/var/jb/Applications/YiKouDai.app" -name "*.plist" -exec chmod 0644 {} \;
# 云端构建机产出的文件时间是乱的，统一一下
find "$PKG" -exec touch -t 202001010000.00 {} \;

cat > "$PKG/DEBIAN/control" <<EOF
Package: $APP_ID
Name: 译口袋
Version: $VERSION
Architecture: iphoneos-arm64
Description: 口袋翻译机：按键说话，手机只做桥梁。
Maintainer: laoda
Section: Applications
EOF
chmod 0644 "$PKG/DEBIAN/control"

cat > "$PKG/DEBIAN/postinst" <<'EOF'
#!/bin/sh
# 装完让桌面出现图标
JB=/var/jb
APP="$JB/Applications/YiKouDai.app"
# 云端构建机产出的文件主人可能是普通账号，系统会拒绝，统一改成 root
chown -R 0:0 "$APP" 2>/dev/null || true
chmod 0755 "$APP/YiKouDai" 2>/dev/null || true
UICACHE="$JB/usr/bin/uicache"
[ -x "$UICACHE" ] || UICACHE=uicache
"$UICACHE" -p "$APP" || true
exit 0
EOF

cat > "$PKG/DEBIAN/postrm" <<'EOF'
#!/bin/sh
# 卸载后清掉桌面图标
JB=/var/jb
UICACHE="$JB/usr/bin/uicache"
[ -x "$UICACHE" ] || UICACHE=uicache
"$UICACHE" -p "$JB/Applications/YiKouDai.app" 2>/dev/null || "$UICACHE" -u 2>/dev/null || true
exit 0
EOF
chmod 0755 "$PKG/DEBIAN/postinst" "$PKG/DEBIAN/postrm"

NAME="$OUT/${APP_ID}_${VERSION}_iphoneos-arm64.deb"
rm -f "$OUT"/*.deb
# --root-owner-group：包里文件的主人一律写成 root，不沿用构建机的账号
if command -v dpkg-deb >/dev/null 2>&1; then
  dpkg-deb --root-owner-group -b "$PKG" "$NAME" >/dev/null
else
  # macOS 构建机没装 dpkg 时用 Python 兜底生成同结构的 deb
  python3 "$ROOT/scripts/make_deb.py" "$PKG" "$NAME" >/dev/null
fi
echo "deb：$NAME"
echo "大小：$(stat -f%z "$NAME") 字节"
shasum -a 256 "$NAME"

echo "== 打 ipa（给巨魔装）=="
# 结构必须是 Payload/xxx.app，巨魔点一下就装；二进制上面已经伪签名过了
IPA_DIR="$ROOT/build/ipa"
rm -rf "$IPA_DIR"
mkdir -p "$IPA_DIR/Payload"
cp -R "$APP" "$IPA_DIR/Payload/YiKouDai.app"
IPA="$OUT/YiKouDai_${VERSION}.ipa"
rm -f "$OUT"/*.ipa
( cd "$IPA_DIR" && zip -q -r "$IPA" Payload )
echo "ipa：$IPA"
echo "大小：$(stat -f%z "$IPA") 字节"
shasum -a 256 "$IPA"
