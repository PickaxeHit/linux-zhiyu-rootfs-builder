#!/usr/bin/env bash
set -euo pipefail
[[ $(id -u) == 0 && $(xbps-uhelper arch) == aarch64 ]] || { echo 'Use a native aarch64 glibc Void container as root' >&2; exit 2; }
[[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "$USERNAME" != root ]] || exit 2
[[ "$HOST_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,62}$ ]] || exit 2
BSP=$(bash "$(dirname "${BASH_SOURCE[0]}")/bsp-source.sh" void)
# XBPS appends its own slash before repository filenames.
BSP=${BSP%/}
# chpasswd consumes one username:password record per line.
if [[ -z "$PASSWORD" || "$PASSWORD" == *$'\n'* || "$PASSWORD" == *$'\r'* ]]; then
    echo 'Initial password must be nonempty and contain no line breaks' >&2
    exit 2
fi
case "$DESKTOP" in
    kde) desktop=(kde-plasma kde-baseapps sddm xorg-minimal xorg-server-xwayland plasma-keyboard); dm=sddm ;;
    gnome) desktop=(gnome-core gnome-console gnome-text-editor gnome-calculator gnome-system-monitor xorg-server-xwayland); dm=gdm ;;
    niri-dux-experimental)
        desktop=(greetd foot fuzzel swaylock xwayland-satellite brightnessctl playerctl
                 xdg-desktop-portal-gnome xdg-desktop-portal-gtk
                 qt6-virtualkeyboard qt6-multimedia upower)
        dm=greetd-dux ;;
    none) desktop=(); dm= ;;
    *) exit 2 ;;
esac
OFFICIAL=https://repo-default.voidlinux.org/current/aarch64
VOIDLINUXCN=https://gitlab.com/api/v4/projects/89736315/packages/generic/xbps/current
T=$(mktemp -d)
# Keep downloaded packages outside the filesystem that will be archived.
build_cache=$(mktemp -d)
# mktemp creates mode 0700; the installed root must be traversable by users.
chmod 0755 "$T" "$build_cache"
cleanup() {
    local m failed=0
    for m in var/cache/xbps tmp run sys proc dev; do
        if mountpoint -q "$T/$m"; then umount -R "$T/$m" || failed=1; fi
    done
    return "$failed"
}
# Never recursively remove a chroot if a mount could not be detached.
trap 'if cleanup; then rm -rf --one-file-system "$T" "$build_cache"; else echo "Failed to unmount rootfs; refusing to remove it" >&2; exit 1; fi' EXIT
ch() { chroot "$T" /usr/bin/env -i HOME=/root PATH=/usr/bin:/bin LANG=C "$@"; }

# Prepare pseudofs before the native package post-install scripts run.
install -d -m755 "$T/dev" "$T/proc" "$T/sys" "$T/run" "$T/etc/xbps.d" \
    "$T/var/db/xbps/keys" "$T/var/cache/xbps"
install -d -m1777 "$T/tmp"
mount --rbind /dev "$T/dev"; mount --make-rslave "$T/dev"
mount -t proc proc "$T/proc"
mount --rbind /sys "$T/sys"; mount --make-rslave "$T/sys"
mount -t tmpfs -o mode=0755,nosuid,nodev tmpfs "$T/run"
mount -t tmpfs -o mode=1777,nosuid,nodev tmpfs "$T/tmp"
mount --bind "$build_cache" "$T/var/cache/xbps"
mount --make-private "$T/var/cache/xbps"

# Bootstrap a real base-system, not the OCI filesystem.
cp -a /var/db/xbps/keys/*.plist "$T/var/db/xbps/keys/"
XBPS_ARCH=aarch64 xbps-install -r "$T" -R "$OFFICIAL" -Sy base-system ca-certificates </dev/null
# Reconfigure base-files natively before the remaining package transactions.
ch xbps-reconfigure -f base-files
rm -f "$T/etc/resolv.conf"
cp -L /etc/resolv.conf "$T/etc/resolv.conf"
# Configure the pinned repository trust before any remote BSP transaction.
keys=(/bsp-keys/*.plist)
test "${#keys[@]}" -eq 1
install -m644 "${keys[0]}" "$T/var/db/xbps/keys/"
printf 'repository=%s\n' "$BSP" > "$T/etc/xbps.d/20-zhiyu.conf"
ch xbps-install -Sy </dev/null
# Test the official and replacement camera ABI before installing it.
upstream=$(ch xbps-query -R -p pkgver libcamera)
replacement=$(ch xbps-query -R -p pkgver libcamera-zhiyu)
series() { sed -nE 's/^[^-]+(-zhiyu)?-([0-9]+\.[0-9]+).*/\2/p' <<< "$1"; }
upstream_abi=$(series "$upstream")
replacement_abi=$(series "$replacement")
printf 'Void libcamera: %s; Zhiyu replacement: %s\n' "$upstream" "$replacement"
[[ -n "$upstream_abi" && "$upstream_abi" == "$replacement_abi" ]] || {
    echo "Camera ABI mismatch: $upstream / $replacement; rebuild and publish the BSP for the current Void ABI" >&2
    exit 1
}
board=(linux-zhiyu-modules linux-zhiyu-headers linux-zhiyu-firmware linux-zhiyu-images libcamera-zhiyu zhiyu-qrtr sensh hexagonrpc zhiyu-sensord zhiyu-camerad qcom-va-driver qslotguard)
ch xbps-install -y -R "$BSP" "${board[@]}" </dev/null
# Bash is the user login shell; dash remains the POSIX shell.
apps=(bash sudo vim NetworkManager bluez dbus elogind polkit rtkit chrony
      pipewire wireplumber wireplumber-elogind alsa-pipewire libspa-bluetooth
      alsa-utils alsa-ucm-conf mesa-freedreno-dri mesa-vulkan-freedreno mesa-opencl
      vulkan-loader libva-utils noto-fonts-ttf noto-fonts-cjk noto-fonts-emoji)
if [[ "$dm" == greetd-dux ]]; then
    template="$(dirname "${BASH_SOURCE[0]}")/../templates/void"
    install -m644 /bsp-keys/voidlinuxcn/62:5a:f4:ab:ac:6b:22:e1:6f:fa:30:1a:8e:d5:04:e0.plist "$T/var/db/xbps/keys/"
    printf 'repository=%s\n' "$VOIDLINUXCN" > "$T/etc/xbps.d/30-voidlinuxcn.conf"
    vcn_patched=(niri qt6-wayland-client)
    ch xbps-install -Sy -R "$VOIDLINUXCN" "${vcn_patched[@]}" dms dux-greeter dux-icons </dev/null
    for pkg in "${vcn_patched[@]}"; do
        repository=$(ch xbps-query -p repository "$pkg")
        if [[ "${repository%/}" != "$VOIDLINUXCN" ]]; then
            echo "Expected the patched $pkg from Void Linux CN, got: $repository" >&2
            exit 1
        fi
        ch xbps-pkgdb -m repolock "$pkg"
        ch xbps-query -p pkgver "$pkg"
    done
    # useradd copies these into the new user's writable DMS/Niri configuration.
    install -Dm644 "$template/niri-user.kdl" "$T/etc/skel/.config/niri/config.kdl"
    install -Dm644 "$template/niri-binds.kdl" "$T/etc/skel/.config/niri/dms/binds.kdl"
fi
ch xbps-install -y -R "$BSP" "${apps[@]}" "${desktop[@]}" </dev/null
# Complete pending package configuration, and prefer the POSIX dash shell.
ch xbps-reconfigure -a
ch xbps-alternatives -s dash
test "$(ch readlink -f /bin/sh)" = "$(ch readlink -f /usr/bin/dash)"

printf '%s\n' "$HOST_NAME" > "$T/etc/hostname"
printf '127.0.0.1 localhost %s\n::1 localhost\n' "$HOST_NAME" > "$T/etc/hosts"
printf 'CHASSIS=tablet\n' > "$T/etc/machine-info"
printf 'LANG=zh_CN.UTF-8\n' > "$T/etc/locale.conf"
sed -i -E 's/^#(en_US.UTF-8 UTF-8|zh_CN.UTF-8 UTF-8)/\1/' "$T/etc/default/libc-locales"
ch xbps-reconfigure -f glibc-locales
# The seat manager grants input devices dynamically; no permanent input access.
groups=(wheel audio video)
if ch getent group render >/dev/null; then groups+=(render); fi
for group in "${groups[@]}"; do ch getent group "$group" >/dev/null; done
group_list=$(IFS=,; echo "${groups[*]}")
login_shell=/usr/bin/bash
if ! ch test -x "$login_shell" || ! grep -Fxq "$login_shell" "$T/etc/shells"; then
    echo "Bash login shell is missing or not registered: $login_shell" >&2
    exit 1
fi
ch useradd -m -G "$group_list" -s "$login_shell" "$USERNAME"
[[ $(ch getent passwd "$USERNAME" | cut -d: -f7) == "$login_shell" ]]
# Void's chpasswd PAM stack uses pam_permit; select the hash explicitly.
printf '%s:%s\n' "$USERNAME" "$PASSWORD" | ch chpasswd -c SHA512
ch passwd -l root
install -d "$T/etc/sudoers.d"
printf '%%wheel ALL=(ALL:ALL) ALL\n' > "$T/etc/sudoers.d/10-wheel"
chmod 440 "$T/etc/sudoers.d/10-wheel"

# Enable services in the persistent runit default runsvdir, not /var/service
# (which may point through /run during boot).
svdir="$T/etc/runit/runsvdir/default"
install -d "$svdir"
enable() {
    local service=${2:-$1}
    test -x "$T/etc/sv/$service/run" || { echo "Missing runit service: $service" >&2; exit 1; }
    ln -sfn "/etc/sv/$service" "$svdir/$1"
}
rm -f "$svdir/dhcpcd" "$svdir/wpa_supplicant"
# Do not enable the elogind runit service alongside dbus; Void D-Bus-activates
# elogind on demand, and running both causes a crash-loop that breaks DRM master
# handoff after suspend/resume.
for svc in dbus NetworkManager bluetoothd sshd chronyd hexagonrpcd-adsp-rootpd hexagonrpcd-adsp-sensorspd zhiyu-sensord; do enable "$svc"; done
if [[ "$dm" == greetd-dux ]]; then
    install -Dm644 "$template/greetd.toml" "$T/etc/greetd/config.toml"
    install -Dm755 "$template/greetd-dux.run" "$T/etc/sv/greetd-dux/run"
    install -Dm644 "$template/zhiyu-touch.kdl" "$T/etc/niri/zhiyu-touch.kdl"
    ln -s /etc/niri/zhiyu-touch.kdl "$T/etc/greetd/niri_overrides.kdl"
    install -Dm644 "$template/90-zhiyu-dux-power-key.conf" \
        "$T/etc/elogind/logind.conf.d/90-zhiyu-dux-power-key.conf"
    install -Dm755 "$template/niri-session" "$T/usr/local/bin/niri-session"
    # Shadow Void's session entry so the greeter starts a user D-Bus session.
    install -Dm644 "$template/niri.desktop" "$T/usr/local/share/wayland-sessions/niri.desktop"
    ch usermod -aG video,input _greeter
    ch install -d -m750 -o _greeter -g "$(ch id -gn _greeter)" /var/cache/dms-greeter
    ch xbps-pkgdb greetd
    if ! grep -Eq '^[[:space:]]*session[[:space:]].*pam_rundir\.so' "$T/etc/pam.d/greetd"; then
        printf '\nsession optional pam_rundir.so\n' >> "$T/etc/pam.d/greetd"
        # Void packages this PAM file as immutable. Preserve the local policy on upgrade.
        printf 'noextract=/etc/pam.d/greetd\n' > "$T/etc/xbps.d/31-greetd-pam.conf"
    fi
    rm -f "$svdir/agetty-tty1" "$svdir/seatd"
    # Keep the standard service name so dms-greeter enable sees it too.
    enable greetd "$dm"

    # Use the packaged default bindings and let per-user config override them.
    sed -e 's/^spawn-at-startup "waybar"$/spawn-at-startup "dms" "run"\nspawn-at-startup "pipewire"/' \
        -e 's/alacritty/foot/g' "$T/usr/share/examples/niri/default-config.kdl" > "$T/etc/niri/config.kdl"
    printf '\ninclude "zhiyu-touch.kdl"\n' >> "$T/etc/niri/config.kdl"
    grep -Fxq 'spawn-at-startup "dms" "run"' "$T/etc/niri/config.kdl"
    grep -Fxq 'spawn-at-startup "pipewire"' "$T/etc/niri/config.kdl"
    niri_session=$(sed -n 's/^Exec=//p' "$T/usr/local/share/wayland-sessions/niri.desktop")
    ch chpst -u "$USERNAME" /usr/bin/test -x "$niri_session"
    ch chpst -u "$USERNAME" /usr/bin/niri validate -c /etc/niri/config.kdl
    ch chpst -u "$USERNAME" /usr/bin/niri validate -c "/home/$USERNAME/.config/niri/config.kdl"
    ch chpst -u "$USERNAME" /usr/bin/test -w "/home/$USERNAME/.config/niri/dms/binds.kdl"
    ch chpst -u _greeter /usr/bin/niri validate -c /etc/greetd/niri_overrides.kdl
    ch chpst -u "$USERNAME" /usr/bin/env HOME="/home/$USERNAME" /usr/bin/dms version
    ch chpst -u _greeter /usr/bin/dms-greeter version
    ch chpst -u _greeter /usr/bin/test -w /var/cache/dms-greeter
    ch xbps-query -p pkgver upower
    qt_core=$(ch xbps-query -p pkgver qt6-core)
    qt_core=${qt_core#qt6-core-}
    for pkg in qt6-wayland-client qt6-multimedia; do
        qt_component=$(ch xbps-query -p pkgver "$pkg")
        qt_component=${qt_component#"$pkg"-}
        if [[ "${qt_component%_*}" != "${qt_core%_*}" ]]; then
            echo "Qt version mismatch: $pkg-$qt_component / qt6-core-$qt_core" >&2
            exit 1
        fi
    done
fi
if [[ -n "$dm" ]]; then
    # Do not run a second system-wide audio daemon: use the user session.
    install -d "$T/etc/pipewire/pipewire.conf.d" "$T/etc/alsa/conf.d"
    if [[ "$dm" != greetd-dux ]]; then
        enable "$dm"
        install -d "$T/etc/xdg/autostart"
        test -f "$T/usr/share/applications/pipewire.desktop"
        ln -sfn /usr/share/applications/pipewire.desktop "$T/etc/xdg/autostart/pipewire.desktop"
    fi
    for file in /usr/share/examples/pipewire/20-pipewire-pulse.conf /usr/share/examples/wireplumber/10-wireplumber.conf /usr/share/alsa/alsa.conf.d/50-pipewire.conf /usr/share/alsa/alsa.conf.d/99-pipewire-default.conf; do test -f "$T$file"; done
    ln -sfn /usr/share/examples/pipewire/20-pipewire-pulse.conf "$T/etc/pipewire/pipewire.conf.d/20-pipewire-pulse.conf"
    ln -sfn /usr/share/examples/wireplumber/10-wireplumber.conf "$T/etc/pipewire/pipewire.conf.d/10-wireplumber.conf"
    ln -sfn /usr/share/alsa/alsa.conf.d/50-pipewire.conf "$T/etc/alsa/conf.d/50-pipewire.conf"
    ln -sfn /usr/share/alsa/alsa.conf.d/99-pipewire-default.conf "$T/etc/alsa/conf.d/99-pipewire-default.conf"
fi
# Use the packaged one-shot runit service only at runtime.
test -x "$T/etc/sv/qsg-mark-successful/finish"
enable qsg-mark-successful
test ! -e "$T/usr/bin/qbootctl"

# The board boots with Android boot images from the BSP, not a distro kernel.
test -x "$T/sbin/init"
test -x "$T/usr/bin/qsg"
ch xbps-query -p pkgver "${board[0]}"
for pkg in "${board[@]}"; do ch xbps-query -p pkgver "$pkg"; done
installed_camera=$(ch xbps-query -p pkgver libcamera-zhiyu)
[[ "$(series "$installed_camera")" == "$upstream_abi" ]] || {
    echo "Installed camera ABI mismatch: $upstream / $installed_camera" >&2
    exit 1
}
if [[ $(readlink "$T/etc/mtab") == /proc/mounts ]]; then ln -sfn /proc/self/mounts "$T/etc/mtab"; fi
ch xbps-pkgdb -a
# Check execution and path traversal with the real service/user credentials.
# A root-only loader check cannot detect EACCES after chpst drops privileges.
test "$(stat -c '%a:%u:%g' "$T")" = '755:0:0'
ch chpst -u fastrpc:fastrpc /usr/bin/test -x /usr/bin/hexagonrpcd
ch chpst -u fastrpc:fastrpc /usr/bin/true
ch chpst -u "$USERNAME" /usr/bin/true
loader=/usr/lib/ld-linux-aarch64.so.1
test -x "$T/usr/bin/zhiyu-cam"
/bin/sh -n "$T/usr/bin/zhiyu-cam"
for f in /usr/bin/qsg /usr/bin/zhiyu-sensord /usr/lib/libzhiyu-camread.so /usr/bin/sensh /usr/bin/hexagonrpcd /usr/lib/dri/qcom_drv_video.so; do
    test -f "$T$f"
    deps=$(ch "$loader" --list "$f")
    printf '%s\n%s\n' "$f" "$deps"
    if grep -q 'not found' <<< "$deps"; then exit 1; fi
done
shopt -s nullglob
camera=("$T"/usr/lib/libcamera.so.*)
((${#camera[@]} > 0))
for f in "${camera[@]}"; do ch "$loader" --list "${f#"$T"}"; done

# Keep the XBPS database and trusted keys, but detach the external cache.
echo "--- External XBPS cache:"
du -sh "$build_cache"
# Leave resolver creation to the default Void network stack on first connection.
rm -f "$T"/etc/ssh/ssh_host_* "$T/etc/resolv.conf" "$T/var/lib/dbus/machine-id" "$T/etc/.pwd.lock"
: > "$T/etc/machine-id"
cleanup
# The runtime mounts and external package cache must not enter the archive.
cache="$T/var/cache/xbps"
[[ -d "$cache" && ! -L "$cache" && "$(realpath "$cache")" == "$(realpath "$T")/var/cache/xbps" ]]
find "$cache" -mindepth 1 -delete
if [[ -n "$(find "$cache" -mindepth 1 -print -quit)" ]]; then
    echo 'XBPS package cache is not empty after cleanup' >&2
    exit 1
fi
# Leave ordinary empty directories for first boot and preserve sticky /tmp.
for dir in run tmp var/tmp; do
    path="$T/$dir"
    [[ -d "$path" && ! -L "$path" && "$(realpath "$path")" == "$(realpath "$T")/$dir" ]]
    find "$path" -mindepth 1 -delete
done
chmod 1777 "$T/tmp" "$T/var/tmp"
test "$(stat -c '%a:%u:%g' "$T")" = '755:0:0'
# Never publish a rootfs with a missing or locked initial user password.
# Verify the SHA-512 crypt format without printing the hash or password.
if ! awk -F: -v user="$USERNAME" '
    $1 == user && $2 ~ /^\$6\$(rounds=[0-9]+\$)?[^$]+\$[^$]+$/ { ok=1 }
    END { exit !ok }
' "$T/etc/shadow"; then
    echo "Initial password hash is missing, locked or invalid for $USERNAME" >&2
    exit 1
fi
echo "Initial user password hash verified."
echo "--- Rootfs size before compression:"
du -sh "$T"
out="void-aarch64-$DESKTOP-rootfs.tar.xz"
tar --numeric-owner --acls --xattrs -C "$T" -I 'xz -9e -T0' -cpf "$out" .
sha256sum "$out" > "$out.sha256"
ls -lh "$out" "$out.sha256"
