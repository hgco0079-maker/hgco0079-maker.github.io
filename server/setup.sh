#!/usr/bin/env bash
# ============================================================
#  تسطيب بوت NEXUS_AI على سيرفر Ubuntu 24.04 (مرة واحدة)
#  بيتشغّل لوحده من move_to_server.bat على الكمبيوتر، بعد ما يبعت:
#    /root/nexus_move.tgz  (‎.env + data/ + مفاتيح *.json + gitcred.txt)
#  الملف ده مفيهوش أي أسرار.
# ============================================================
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

REPO="hgco0079-maker/nexus-ai-bot"
HOME_DIR=/opt/nexus
BOT=$HOME_DIR/bot
PKG=/root/nexus_move.tgz
TMP=/root/nexus_move

say()  { printf '\n\033[1;36m[%s] %s\033[0m\n' "$1" "$2"; }
ok()   { printf '   \033[1;32m✔ %s\033[0m\n' "$1"; }
die()  { trap - ERR; printf '\n\033[1;31m✖ %s\033[0m\n' "$1"; printf 'ابعت صورة الشاشة دي.\n'; exit 1; }
trap 'die "حصلت مشكلة في السطر $LINENO."' ERR

[ "$(id -u)" = 0 ] || die "لازم يتشغّل كـ root."
[ -f "$PKG" ] || die "ملفات البوت ماوصلتش ($PKG)."

say 1 "بحدّث السيرفر وبسطّب البرامج (ممكن ياخد 3-5 دقايق)…"
apt-get update -qq
apt-get -y -qq -o Dpkg::Options::="--force-confold" upgrade >/dev/null
apt-get -y -qq install git curl python3-venv python3-pip ufw fail2ban unattended-upgrades \
    fonts-noto-core fonts-kacst fonts-hosny-amiri \
    libreoffice-writer-nogui libreoffice-calc-nogui libreoffice-impress-nogui >/dev/null
ok "البرامج اتسطّبت"

say 2 "بظبط الساعة والذاكرة الاحتياطية…"
timedatectl set-timezone Asia/Riyadh   # التقرير الصباحي والمواعيد بتوقيت مكة
if ! swapon --show | grep -q /swapfile; then
    fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
    grep -q '/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
ok "توقيت مكة + 2GB ذاكرة احتياطية"

say 3 "بسطّب cloudflared (رابط لوحة التحكم)…"
if ! command -v cloudflared >/dev/null; then
    curl -fsSL -o /tmp/cloudflared.deb \
        https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64.deb
    dpkg -i /tmp/cloudflared.deb >/dev/null && rm -f /tmp/cloudflared.deb
fi
ok "cloudflared $(cloudflared --version 2>/dev/null | awk '{print $3}')"

say 4 "بفك ملفات البوت اللي جت من الكمبيوتر…"
rm -rf "$TMP" && mkdir -p "$TMP" && tar -xzf "$PKG" -C "$TMP"
[ -f "$TMP/.env" ] || die "ملف .env مش موجود في الملفات اللي اتبعتت."
GUSER=$(sed -n 's/^username=//p' "$TMP/gitcred.txt" 2>/dev/null | head -1 || true)
GPASS=$(sed -n 's/^password=//p' "$TMP/gitcred.txt" 2>/dev/null | head -1 || true)
[ -n "$GPASS" ] || die "مفتاح GitHub ماوصلش (gitcred.txt)."
GUSER=${GUSER:-x-access-token}
ok "الملفات وصلت"

say 5 "بنزّل كود البوت من GitHub…"
id nexus >/dev/null 2>&1 || useradd -r -m -d "$HOME_DIR" -s /bin/bash nexus
mkdir -p "$HOME_DIR"
printf 'https://%s:%s@github.com\n' "$GUSER" "$GPASS" > "$HOME_DIR/.git-credentials"
chmod 600 "$HOME_DIR/.git-credentials"
chown -R nexus:nexus "$HOME_DIR"
if [ -d "$BOT/.git" ]; then
    sudo -u nexus git -C "$BOT" pull -q
else
    sudo -u nexus git -c credential.helper=store clone -q "https://github.com/$REPO.git" "$BOT"
fi
sudo -u nexus git -C "$BOT" config credential.helper store
sudo -u nexus git -C "$BOT" config user.name "NEXUS_AI server"
ok "الكود نزل: $(sudo -u nexus git -C "$BOT" log --oneline -1)"

say 6 "بنقل الإعدادات والبيانات…"
cp "$TMP/.env" "$BOT/.env"
find "$TMP" -maxdepth 1 -name '*.json' -exec cp {} "$BOT/" \;
mkdir -p "$BOT/data"
[ -d "$TMP/data" ] && cp -a "$TMP/data/." "$BOT/data/"
python3 "$BOT/deploy/fix_env.py" "$BOT/.env" "$BOT"
chmod 600 "$BOT/.env" "$BOT"/*.json 2>/dev/null || true
chown -R nexus:nexus "$HOME_DIR"
ok "الإعدادات اتنقلت"

say 7 "بجهّز Python والمكتبات (2-4 دقايق)…"
sudo -u nexus python3 -m venv "$BOT/.venv"
sudo -u nexus "$BOT/.venv/bin/pip" install -q -U pip
sudo -u nexus "$BOT/.venv/bin/pip" install -q -r "$BOT/deploy/requirements-server.txt"
ok "المكتبات جاهزة"

say 8 "بحمي السيرفر…"
ufw allow OpenSSH >/dev/null && ufw --force enable >/dev/null
systemctl enable --now fail2ban >/dev/null 2>&1 || true
ok "الجدار الناري شغال (SSH بس) + حماية من تخمين الباسورد"

say 9 "بشغّل البوت…"
cp "$BOT/deploy/nexus-bot.service" /etc/systemd/system/nexus-bot.service
systemctl daemon-reload
systemctl enable nexus-bot >/dev/null 2>&1
BEFORE=$(wc -l < "$BOT/data/runner.log" 2>/dev/null || echo 0)
systemctl restart nexus-bot
STARTED=0
for _ in $(seq 1 45); do
    sleep 2
    if tail -n +"$((BEFORE + 1))" "$BOT/data/runner.log" 2>/dev/null | grep -q "Uvicorn running"; then
        STARTED=1; break
    fi
done
if [ "$STARTED" != 1 ] || ! systemctl is-active --quiet nexus-bot; then
    tail -n 25 "$BOT/data/runner.log" 2>/dev/null || true
    die "البوت مااشتغلش (آخر سطور السجل فوق)."
fi

rm -rf "$TMP" "$PKG"
trap - ERR
printf '\n\033[1;32m✅ البوت اشتغل على السيرفر.\033[0m\n'
printf 'ابعتله رسالة على تليجرام واتأكد إنه بيرد.\n\n'
