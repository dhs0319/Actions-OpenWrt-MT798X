#!/bin/bash
# 参考 VIKINGYFY/OpenWRT-CI 的 Handles.sh，修补内容迁移自原 istore/diy-part2.sh、diy-partX.sh、25.12/diy-part2.sh

FEEDS_PATH="./feeds"
PACKAGE_PATH="./package"

#修补命令统一入口：FIX <名称> <守卫目录> <命令...>
#守卫目录不存在时直接跳过，保证在 bash -e 下不中断
FIX() {
	local NAME=$1
	local GUARD=$2
	shift 2

	[ -n "$GUARD" ] && [ -d "$GUARD" ] || return 0

	echo " "
	if "$@"; then
		echo "$NAME has been fixed!"
	else
		echo "$NAME fix failed; continuing!"
	fi
}

#菜单迁移：MOVE_MENU <插件目录> <原路径> <新路径> <原父级> <新父级>
MOVE_MENU() {
	local DIR=$1
	find "$DIR" -type f -exec sed -i "s|admin/services/$2|admin/$3/$2|g" {} + && \
	find "$DIR" -type f -exec sed -i "s/\"parent\": \"luci.$4\"/\"parent\": \"luci.$5\"/g" {} +
}

#QuickStart 首页温度显示修复（替换 istore_backend.lua）
CUSTOM_LUA="$GITHUB_WORKSPACE/istore/istore_backend.lua"
TARGET_LUA=$(find $FEEDS_PATH $PACKAGE_PATH -name "istore_backend.lua" -type f 2>/dev/null | head -n 1)
if [ -n "$TARGET_LUA" ] && [ -f "$CUSTOM_LUA" ]; then
	FIX "quickstart" "$(dirname "$TARGET_LUA")" cp -f "$CUSTOM_LUA" "$TARGET_LUA"
fi

#libxcrypt 编译参数修复：禁用 werror，注入 -fcommon
XCRYPT_MK="$FEEDS_PATH/packages/libs/libxcrypt/Makefile"
FIX "libxcrypt" "$(dirname "$XCRYPT_MK")" sed -i \
	"s/CONFIGURE_ARGS[ \t]*+=[ \t]*/&--disable-werror /; s/TARGET_CFLAGS[ \t]*+=[ \t]*/&-fcommon /" \
	"$XCRYPT_MK"

#修改tailscale菜单位置：服务 -> VPN
TS_DIR=$(find $FEEDS_PATH $PACKAGE_PATH -type d -name "luci-app-tailscale-community" 2>/dev/null | head -n 1)
FIX "tailscale-community" "$TS_DIR" find "$TS_DIR" -type f -name "*.json" -exec sed -i \
	's|admin/services/tailscale|admin/vpn/tailscale|g; s/"parent": "luci.services"/"parent": "luci.vpn"/g' {} +

#修改ksmbd菜单位置：服务 -> NAS
KSMBD_DIR=$(find $FEEDS_PATH/luci -type d -name "luci-app-ksmbd" 2>/dev/null | head -n 1)
FIX "ksmbd" "$KSMBD_DIR" MOVE_MENU "$KSMBD_DIR" "ksmbd" "nas" "services" "nas"

#修改openlist2菜单位置：服务 -> NAS
OPENLIST2_DIR=$(find $FEEDS_PATH $PACKAGE_PATH -type d -name "luci-app-openlist2" 2>/dev/null | head -n 1)
FIX "openlist2" "$OPENLIST2_DIR" MOVE_MENU "$OPENLIST2_DIR" "openlist2" "nas" "services" "nas"

#Ruby 默认关闭 YJIT，避免引入 rust/host
RUBY_MK=$(find $FEEDS_PATH -name "Makefile" -path "*/lang/ruby/Makefile" 2>/dev/null | head -n 1)
FIX "ruby-yjit" "$(dirname "${RUBY_MK:-/nonexistent/x}")" sed -i \
	'/config RUBY_ENABLE_YJIT/,/help/{s/default y.*/default n/g}' "$RUBY_MK"

#内核配置追加（OpenWrt 25.x / kernel 6.12+）：eBPF、XDP、conntrack 增强
KCONF_DIR="./target/linux/mediatek/filogic"
APPEND_KCONF() {
	local CONF
	for CONF in "$KCONF_DIR"/config-*; do
		[ -f "$CONF" ] || continue
		cat >> "$CONF" << 'EOF'

# Cgroup BPF（daed 必需，SOCK_CGROUP_DATA 已被自动选中）
CONFIG_CGROUP_BPF=y

# eBPF 增强（BPF/BPF_SYSCALL/BPF_JIT 已是 25.x 默认值）
CONFIG_BPF_JIT_ALWAYS_ON=y

# eBPF 网络调度（NET_SCHED 已是默认值）
CONFIG_NET_CLS_ACT=y
CONFIG_NET_ACT_BPF=m
CONFIG_NET_CLS_BPF=m

# XDP / 高速数据路径
CONFIG_XDP_SOCKETS=y
CONFIG_BPF_STREAM_PARSER=y

# 诊断接口（INET_DIAG 已是默认值）
CONFIG_INET_TCP_DIAG=y

# Conntrack 增强（EVENTS/CT_NETLINK 已是默认值）
CONFIG_NF_CONNTRACK_TIMESTAMP=y
CONFIG_NF_CONNTRACK_LABELS=y
EOF
	done
}
FIX "kernel-config" "$KCONF_DIR" APPEND_KCONF

#默认启用 2.4G / 5G Wi-Fi（mtwifi-cfg-ucode）：迁移自 25.12-s20-highpower 分支的 diy-part2.sh
#默认 SSID 为 ImmortalWrt-2.4G / ImmortalWrt-5G，且为开放（无密码）热点，首次开机后请立即设置密码
MTWIFI_UC="package/mtk/applications/mtwifi-cfg-ucode/files/lib/wifi/mtwifi.uc"
if [ -f "$MTWIFI_UC" ]; then
    # 显式写入 disabled: 0，避免默认配置缺少开关字段
    if ! grep -q '"disabled": 0' "$MTWIFI_UC"; then
        sed -i 's/"serialize": 1/"serialize": 1,\n        "disabled": 0/' "$MTWIFI_UC"
        sed -i 's/"encryption": "none"/"encryption": "none",\n        "disabled": 0/' "$MTWIFI_UC"
    fi
    echo "✅ mtwifi.uc 已显式设置默认启用 Wi-Fi (disabled=0)"
fi

MTWIFI_HOTPLUG="package/mtk/applications/mtwifi-cfg-ucode/files/etc/hotplug.d/net/10-mtwifi-detect"
if [ -f "$MTWIFI_HOTPLUG" ]; then
    cat > "$MTWIFI_HOTPLUG" << 'HOTPLUG'
#!/bin/sh

[ "${ACTION}" = "add" ] && [ "${INTERFACE%%[0-9]}" = "ra" ] && {
	need_up=0
	if [ ! -s /etc/config/wireless ] || ! grep -q "config wifi-device" /etc/config/wireless 2>/dev/null; then
		need_up=1
	fi
	/sbin/wifi config
	[ "$need_up" = "1" ] && /sbin/wifi up
}
HOTPLUG
    echo "✅ 10-mtwifi-detect 已修复空 wireless 文件判定"
fi

mkdir -p files/etc/uci-defaults
cat > files/etc/uci-defaults/99-mtwifi-default-enable << 'WIFIDEF'
#!/bin/sh

# 首次启动确保 MTK 2.4G / 5G Wi-Fi 已生成配置并处于启用状态
/sbin/wifi config >/dev/null 2>&1 || true

chip=""
if [ -f /etc/wireless/l1profile.dat ]; then
	chip="$(sed -n 's/^INDEX0=\([A-Za-z0-9_]*\).*/\1/p' /etc/wireless/l1profile.dat | head -n 1)"
fi

ensure_mtwifi_band() {
	local dev="$1" phy="$2" band="$3" dbdc_main="$4" htmode="$5" noscan="$6" ssid="$7"
	local iface="default_${dev}"

	if [ "$(uci -q get wireless."${dev}")" != "wifi-device" ]; then
		uci -q batch <<-EOF
			set wireless.${dev}=wifi-device
			set wireless.${dev}.type='mtwifi'
			set wireless.${dev}.phy='${phy}'
			set wireless.${dev}.band='${band}'
			set wireless.${dev}.dbdc_main='${dbdc_main}'
			set wireless.${dev}.channel='auto'
			set wireless.${dev}.txpower='100'
			set wireless.${dev}.htmode='${htmode}'
			set wireless.${dev}.country='CN'
			set wireless.${dev}.mu_beamformer='1'
			set wireless.${dev}.noscan='${noscan}'
			set wireless.${dev}.serialize='1'
			set wireless.${dev}.disabled='0'
		EOF
	else
		uci -q set wireless."${dev}".disabled='0'
	fi

	if [ "$(uci -q get wireless."${iface}")" != "wifi-iface" ]; then
		uci -q batch <<-EOF
			set wireless.${iface}=wifi-iface
			set wireless.${iface}.device='${dev}'
			set wireless.${iface}.network='lan'
			set wireless.${iface}.mode='ap'
			set wireless.${iface}.ssid='${ssid}'
			set wireless.${iface}.encryption='none'
			set wireless.${iface}.disabled='0'
		EOF
	else
		uci -q set wireless."${iface}".disabled='0'
	fi
}

if [ -n "$chip" ]; then
	ensure_mtwifi_band "${chip}_1_1" "ra0"  "2g" "1" "HE40"  "1" "ImmortalWrt-2.4G"
	ensure_mtwifi_band "${chip}_1_2" "rax0" "5g" "0" "HE160" "0" "ImmortalWrt-5G"
	uci -q commit wireless
fi

exit 0
WIFIDEF
chmod 0755 files/etc/uci-defaults/99-mtwifi-default-enable

echo "mtwifi default Wi-Fi settings have been applied!"
