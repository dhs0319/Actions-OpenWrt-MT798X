#!/usr/bin/env python3
"""Validate S20P radio, SONiC FullCone NAT and the proxy selected in the shared main configuration."""
import pathlib
import sys

# SONiC FullCone is built into nf_nat_core and nft_masq.ko; enabling the standalone
# fullcone modules next to it registers the "fullcone" expression twice.
FORBIDDEN_SYMBOLS = (
    'MTK_MT_WIFI_MT7986_20260601',
    'PACKAGE_kmod-nft-fullcone',
    'PACKAGE_kmod-ipt-fullconenat',
)
FORBIDDEN_PACKAGES = {'kmod-nft-fullcone', 'kmod-ipt-fullconenat'}

SONIC_PATCHES = {
    'target/linux/generic/hack-6.12/984-add-sonic-fullcone-support.patch': (
        'result->dst.dir = IP_CT_DIR_ORIGINAL;',
        'nf_nat_manip_src_locks',
    ),
    'target/linux/generic/hack-6.12/986-add-sonic-fullcone-to-nft.patch': (
        'NFPROTO_UNSPEC',
        'nft_fullcone_init',
    ),
    'target/linux/generic/hack-6.12/987-sonic-fullcone-fix-races-and-drops.patch': (
        'nf_nat_3_tuple_taken',
        'nf_nat_used_3_tuple',
    ),
    'package/network/config/firewall4/patches/001-firewall4-add-support-for-fullcone-nat.patch': (
        'to :1024-65535',
        'FULLCONE_PROTOS',
    ),
    'package/network/config/firewall4/patches/002-firewall4-zone-fullcone-default-on.patch': (
        'counter fullcone',
    ),
    'package/network/utils/nftables/patches/003-nftables-handle-fullcone-in-json-parser-and-optimizer.patch': (
        'NFT_NAT_FULLCONE',
    ),
}


def selections(path):
    result = {}
    for raw in pathlib.Path(path).read_text().splitlines():
        line = raw.split(' #', 1)[0].strip()
        if line.startswith('CONFIG_') and '=' in line:
            key, value = line.split('=', 1)
            result[key.removeprefix('CONFIG_')] = value
    return result


def required_symbols(seed):
    required = {
        'TARGET_mediatek', 'TARGET_mediatek_filogic',
        'TARGET_DEVICE_mediatek_filogic_DEVICE_clx_s20p',
        'PACKAGE_kmod-mediatek_hnat', 'PACKAGE_kmod-mt_wifi',
        'PACKAGE_kmod-warp', 'PACKAGE_kmod-conninfra',
        'MTK_CHIP_MT7986', 'MTK_MT_WIFI_DRIVER_VERSION_7673',
        'MTK_FIRST_IF_IPAILNA', 'MTK_FIRST_IF_EEPROM_FLASH',
        'PACKAGE_luci-app-mtwifi-cfg', 'PACKAGE_firewall4',
        'PACKAGE_kmod-nft-nat', 'PACKAGE_nftables-json',
        'PACKAGE_luci-app-turboacc-mtk',
    }
    for app, packages in {
        'nikki': ('nikki',),
        'homeproxy': ('sing-box',),
        'rtp2httpd': ('rtp2httpd',),
        'ddns-go': ('ddns-go',),
        'upnp': ('miniupnpd-nftables',),
        'oaf': ('appfilter', 'kmod-oaf'),
    }.items():
        if seed.get('PACKAGE_luci-app-' + app) == 'y':
            required.add('PACKAGE_luci-app-' + app)
            required.update('PACKAGE_' + pkg for pkg in packages)
    return required


def verify_sonic_patches(tree_path):
    tree = pathlib.Path(tree_path)
    for rel, markers in SONIC_PATCHES.items():
        path = tree / rel
        if not path.is_file():
            raise SystemExit(f'Missing required SONiC FullCone patch: {rel}')
        text = path.read_text(errors='replace')
        for marker in markers:
            if marker not in text:
                raise SystemExit(f'Patch {rel} is missing expected fix marker: {marker}')


def main():
    mode, target, seed_path, *extra = sys.argv[1:]
    required = required_symbols(selections(seed_path))
    if mode == 'config':
        config = selections(target)
        missing = sorted(key for key in required if config.get(key) != 'y')
        if missing:
            raise SystemExit('Missing enabled configuration: ' + ', '.join(missing))
        conflicts = sorted(key for key in FORBIDDEN_SYMBOLS if config.get(key) in ('y', 'm'))
        if conflicts:
            raise SystemExit('Conflicting symbols enabled: ' + ', '.join(conflicts))
        if extra:
            verify_sonic_patches(extra[0])
        print(f'S20P highpower: {len(required)} required selections retained, no conflicting FullCone modules'
              + ('; SONiC FullCone patches verified' if extra else ''))
    elif mode == 'image':
        root = pathlib.Path(target)
        images = list(root.glob('*clx_s20p*sysupgrade*.bin'))
        if len(images) != 1 or images[0].stat().st_size == 0:
            raise SystemExit('Expected exactly one nonempty S20P sysupgrade image')
        manifests = list(root.glob('*clx_s20p*.manifest'))
        if not manifests:
            manifests = list(root.glob('*.manifest'))
        if len(manifests) != 1:
            raise SystemExit('Expected one S20P or single-device target manifest')
        packages = {line.split(' - ', 1)[0] for line in manifests[0].read_text().splitlines()}
        wanted = {key.removeprefix('PACKAGE_') for key in required if key.startswith('PACKAGE_')}
        missing = sorted(wanted - packages)
        if missing:
            raise SystemExit('Manifest missing packages: ' + ', '.join(missing))
        unexpected = sorted(FORBIDDEN_PACKAGES & packages)
        if unexpected:
            raise SystemExit('Manifest contains conflicting FullCone packages: ' + ', '.join(unexpected))
        print(f'Image {images[0].name}: {images[0].stat().st_size} bytes; {len(wanted)} required packages verified')
    else:
        raise SystemExit('Mode must be config or image')


if __name__ == '__main__':
    main()
