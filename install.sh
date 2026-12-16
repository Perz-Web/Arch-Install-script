#!/usr/bin/env bash
# Automatic Arch Linux installer (UEFI, GPT, ext4, GRUB, selectable desktop(s) + login manager)
set -Eeuo pipefail

# ───────────────────────── Colors & helpers ─────────────────────────
if [[ -t 1 ]]; then
    RED=$'\e[1;31m'; GREEN=$'\e[1;32m'; YELLOW=$'\e[1;33m'
    BLUE=$'\e[1;34m'; MAGENTA=$'\e[1;35m'; CYAN=$'\e[1;36m'
    BOLD=$'\e[1m'; DIM=$'\e[2m'; RESET=$'\e[0m'
else
    RED=""; GREEN=""; YELLOW=""; BLUE=""; MAGENTA=""; CYAN=""; BOLD=""; DIM=""; RESET=""
fi

STEP=0
TOTAL_STEPS=8

banner() {
    printf '%s' "$CYAN"
    cat <<'ART'
    _             _       ___           _        _ _
   / \   _ __ ___| |__   |_ _|_ __  ___| |_ __ _| | | ___ _ __
  / _ \ | '__/ __| '_ \   | || '_ \/ __| __/ _` | | |/ _ \ '__|
 / ___ \| | | (__| | | |  | || | | \__ \ || (_| | | |  __/ |
/_/   \_\_|  \___|_| |_| |___|_| |_|___/\__\__,_|_|_|\___|_|
ART
    printf '%s' "$RESET"
    printf '%*s%sBuilt by %sPerz%s\n\n' 40 "" "$DIM" "$BOLD$MAGENTA" "$RESET"
}

step()    { STEP=$((STEP + 1)); printf '\n%s[%d/%d]%s %s%s%s\n' "$MAGENTA" "$STEP" "$TOTAL_STEPS" "$RESET" "$BOLD" "$*" "$RESET"; }
info()    { printf '%s::%s %s\n' "$BLUE" "$RESET" "$*"; }
ok()      { printf '%s✔%s  %s\n' "$GREEN" "$RESET" "$*"; }
warn()    { printf '%s!%s  %s\n' "$YELLOW" "$RESET" "$*"; }
err()     { printf '%s✘%s  %s\n' "$RED" "$RESET" "$*" >&2; }
die()     { err "$*"; exit 1; }
ask()     { printf '%s?%s  %s' "$CYAN" "$RESET" "$1"; }

trap 'err "Failed at line $LINENO: $BASH_COMMAND"' ERR
trap 'unset USER_PASS USER_PASS_CONFIRM ROOT_PASS ROOT_PASS_CONFIRM 2>/dev/null || true' EXIT

# ───────────────────────── Pre-flight checks ─────────────────────────
banner

[[ $EUID -eq 0 ]]                  || die "Run this script as root."
[[ -d /sys/firmware/efi/efivars ]] || die "Not booted in UEFI mode. This script only supports UEFI."

info "Checking internet connection..."
ping -c 1 -W 3 archlinux.org &>/dev/null || die "No internet connection. Connect first (iwctl / nmcli)."
ok "Online"

# ───────────────────────── Drive selection ─────────────────────────
step "Select target drive"

mapfile -t DISKS < <(lsblk -dpnro NAME,TYPE | awk '$2=="disk"{print $1}')
[[ ${#DISKS[@]} -gt 0 ]] || die "No disks found."

echo ""
for i in "${!DISKS[@]}"; do
    d="${DISKS[$i]}"
    size=$(lsblk -dnro SIZE "$d")
    model=$(lsblk -dno MODEL "$d" | sed 's/[[:space:]]*$//')
    printf '  %s%d)%s %s%-16s%s %s%-8s%s %s\n' \
        "$YELLOW" "$((i + 1))" "$RESET" "$BOLD" "$d" "$RESET" "$GREEN" "$size" "$RESET" "${model:-unknown}"
done
echo ""

while true; do
    ask "Enter choice [1-${#DISKS[@]}]: "
    read -r CHOICE
    if [[ "$CHOICE" =~ ^[0-9]+$ ]] && (( CHOICE >= 1 && CHOICE <= ${#DISKS[@]} )); then
        DISK="${DISKS[$((CHOICE - 1))]}"
        break
    fi
    err "Invalid choice."
done

# nvme0n1 / mmcblk0 need a "p" before the partition number
if [[ "$DISK" =~ [0-9]$ ]]; then PART_PREFIX="${DISK}p"; else PART_PREFIX="$DISK"; fi
EFI_PART="${PART_PREFIX}1"
ROOT_PART="${PART_PREFIX}2"
ok "Selected ${BOLD}$DISK${RESET}"

# ───────────────────────── System configuration ─────────────────────────
step "System configuration"

ask "Hostname [Arch]: ";                   read -r HOSTNAME;  HOSTNAME="${HOSTNAME:-Arch}"
ask "Timezone [America/Toronto]: ";        read -r TIMEZONE;  TIMEZONE="${TIMEZONE:-America/Toronto}"
ask "Locale [en_CA.UTF-8]: ";              read -r LOCALE;    LOCALE="${LOCALE:-en_CA.UTF-8}"

[[ -f "/usr/share/zoneinfo/$TIMEZONE" ]] || die "Invalid timezone: $TIMEZONE"
grep -q "^#\?$LOCALE " /etc/locale.gen   || die "Invalid locale: $LOCALE"

ask "Username: "; read -r USERNAME
while [[ ! "$USERNAME" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; do
    err "Invalid username (lowercase letters, digits, - and _ only)."
    ask "Username: "; read -r USERNAME
done

read_password() {  # $1 = label, $2 = output variable name
    local pass confirm
    while true; do
        printf '%s?%s  Enter password for %s: ' "$CYAN" "$RESET" "$1"; read -rs pass; echo ""
        printf '%s?%s  Confirm password for %s: ' "$CYAN" "$RESET" "$1"; read -rs confirm; echo ""
        if [[ -n "$pass" && "$pass" == "$confirm" ]]; then
            printf -v "$2" '%s' "$pass"
            return
        fi
        err "Passwords do not match or are empty. Try again."
    done
}

read_password "$USERNAME" USER_PASS
read_password "root" ROOT_PASS

# ───────────────────────── Desktop & login manager ─────────────────────────
step "Select desktop environment(s) and login manager"

# Add or remove desktops here: key, label, and the packages each one needs.
DE_KEYS=(plasma gnome xfce cinnamon mate lxqt budgie i3 sway hyprland niri)

# Window managers that only run on Wayland (LightDM and LXDM can't start these)
WAYLAND_ONLY=(sway hyprland niri)

declare -A DE_LABEL=(
    [plasma]="KDE Plasma"
    [gnome]="GNOME"
    [xfce]="XFCE"
    [cinnamon]="Cinnamon"
    [mate]="MATE"
    [lxqt]="LXQt"
    [budgie]="Budgie"
    [i3]="i3 (tiling window manager, X11)"
    [sway]="Sway (tiling window manager, Wayland)"
    [hyprland]="Hyprland (tiling window manager, Wayland)"
    [niri]="niri (scrollable-tiling window manager, Wayland)"
)

declare -A DE_PKGS=(
    [plasma]="plasma konsole kate dolphin"
    [gnome]="gnome gnome-tweaks"
    [xfce]="xorg-server xfce4 xfce4-goodies"
    [cinnamon]="xorg-server cinnamon nemo-fileroller gnome-terminal"
    [mate]="xorg-server mate mate-extra"
    [lxqt]="xorg-server lxqt"
    [budgie]="xorg-server budgie gnome-terminal nautilus"
    [i3]="xorg-server xorg-xinit i3-wm i3status i3lock dmenu xterm"
    [sway]="sway swaybg swaylock swayidle foot wmenu waybar xdg-desktop-portal-wlr"
    [hyprland]="hyprland kitty wofi waybar xdg-desktop-portal-hyprland polkit-kde-agent qt5-wayland qt6-wayland"
    [niri]="niri alacritty fuzzel waybar xdg-desktop-portal-gnome xdg-desktop-portal-gtk polkit-gnome"
)

# Login managers: key order matches the menu numbers below.
DM_KEYS=(gdm sddm lightdm lxdm)

declare -A DM_LABEL=(
    [gdm]="GDM      (GNOME's login manager)"
    [sddm]="SDDM     (KDE's login manager)"
    [lightdm]="LightDM  (lightweight, works with any desktop)"
    [lxdm]="LXDM     (minimal, X11 only)"
)

declare -A DM_PKGS=(
    [gdm]="gdm"
    [sddm]="sddm"
    [lightdm]="lightdm lightdm-gtk-greeter"
    [lxdm]="lxdm"
)

echo ""
printf '%sDesktop environments & window managers%s\n' "$BOLD" "$RESET"
for i in "${!DE_KEYS[@]}"; do
    printf '  %s%d)%s %s\n' "$YELLOW" "$((i + 1))" "$RESET" "${DE_LABEL[${DE_KEYS[$i]}]}"
done
printf '  %s0)%s %s\n' "$YELLOW" "$RESET" "None (command-line only)"
echo ""

SELECTED_DES=()
while true; do
    ask "Choose one or more, e.g. 1 3 (or 0 for none) [1]: "
    read -r DE_INPUT
    DE_INPUT="${DE_INPUT:-1}"
    DE_INPUT="${DE_INPUT//,/ }"

    SELECTED_DES=()
    declare -A SEEN=()
    valid=true
    [[ -n "${DE_INPUT//[[:space:]]/}" ]] || valid=false

    for n in $DE_INPUT; do
        if [[ "$n" == "0" ]]; then
            # "0" is only valid on its own
            [[ "$DE_INPUT" =~ ^[[:space:]]*0[[:space:]]*$ ]] || valid=false
        elif [[ "$n" =~ ^[0-9]+$ ]] && (( 10#$n >= 1 && 10#$n <= ${#DE_KEYS[@]} )); then
            key="${DE_KEYS[$((10#$n - 1))]}"
            if [[ -z "${SEEN[$key]:-}" ]]; then
                SEEN[$key]=1
                SELECTED_DES+=("$key")
            fi
        else
            valid=false
        fi
    done
    unset SEEN

    if $valid; then break; fi
    err "Invalid selection."
done

DM="none"
DM_SERVICE=""
DE_SUMMARY="None (command-line only)"

if (( ${#SELECTED_DES[@]} > 0 )); then
    names=()
    for key in "${SELECTED_DES[@]}"; do names+=("${DE_LABEL[$key]}"); done
    DE_SUMMARY="${names[0]}"
    for name in "${names[@]:1}"; do DE_SUMMARY+=", $name"; done

    # Pick a sensible default login manager based on the first desktop chosen
    case "${SELECTED_DES[0]}" in
        plasma|sway|hyprland|niri) DM_DEFAULT=1 ;;   # SDDM (handles Wayland sessions)
        gnome)                     DM_DEFAULT=1 ;;   # GDM
        *)                         DM_DEFAULT=1 ;;   # LightDM
    esac
    NONE_NUM=$(( ${#DM_KEYS[@]} + 1 ))

    echo ""
    printf '%sLogin manager%s\n' "$BOLD" "$RESET"
    for i in "${!DM_KEYS[@]}"; do
        mark=""
        (( i + 1 == DM_DEFAULT )) && mark=" ${GREEN}(recommended)${RESET}"
        printf '  %s%d)%s %s%s\n' "$YELLOW" "$((i + 1))" "$RESET" "${DM_LABEL[${DM_KEYS[$i]}]}" "$mark"
    done
    printf '  %s%d)%s %s\n' "$YELLOW" "$NONE_NUM" "$RESET" "None (log in on the console and start the desktop manually)"
    echo ""

    while true; do
        ask "Enter choice [1-${NONE_NUM}] [${DM_DEFAULT}]: "
        read -r DM_CHOICE
        DM_CHOICE="${DM_CHOICE:-$DM_DEFAULT}"
        if [[ "$DM_CHOICE" =~ ^[0-9]+$ ]] && (( 10#$DM_CHOICE >= 1 && 10#$DM_CHOICE <= NONE_NUM )); then
            if (( 10#$DM_CHOICE == NONE_NUM )); then
                DM="none"
            else
                DM="${DM_KEYS[$((10#$DM_CHOICE - 1))]}"
                DM_SERVICE="$DM"
            fi
            break
        fi
        err "Invalid choice."
    done

    # Wayland-only sessions won't show up in LightDM / LXDM
    if [[ "$DM" == "lightdm" || "$DM" == "lxdm" ]]; then
        for key in "${SELECTED_DES[@]}"; do
            for wl in "${WAYLAND_ONLY[@]}"; do
                [[ "$key" == "$wl" ]] && warn "${DE_LABEL[$key]} is Wayland-only and may not start from ${DM}. SDDM or GDM is safer."
            done
        done
    fi
fi

if [[ "$DM" == "none" ]]; then DM_SUMMARY="None"; else DM_SUMMARY="${DM_LABEL[$DM]%% *}"; fi
ok "Desktop(s): ${BOLD}${DE_SUMMARY}${RESET}  |  Login manager: ${BOLD}${DM_SUMMARY}${RESET}"

# ───────────────────────── Confirmation ─────────────────────────
echo ""
printf '%s┌──────────────── Summary ────────────────┐%s\n' "$YELLOW" "$RESET"
printf '  Disk:      %s%s%s\n' "$BOLD" "$DISK" "$RESET"
printf '  Hostname:  %s\n' "$HOSTNAME"
printf '  Timezone:  %s\n' "$TIMEZONE"
printf '  Locale:    %s\n' "$LOCALE"
printf '  User:      %s\n' "$USERNAME"
printf '  Desktop:   %s\n' "$DE_SUMMARY"
printf '  Login mgr: %s\n' "$DM_SUMMARY"
printf '%s└─────────────────────────────────────────┘%s\n' "$YELLOW" "$RESET"
echo ""
printf '%sWARNING:%s ALL DATA on %s%s%s will be %sERASED%s.\n' "$RED" "$RESET" "$BOLD" "$DISK" "$RESET" "$RED" "$RESET"
ask "Type the disk name (${DISK}) to confirm: "
read -r CONFIRM
[[ "$CONFIRM" == "$DISK" ]] || die "Confirmation did not match. Aborting."

# ───────────────────────── Partitioning ─────────────────────────
step "Partitioning $DISK"

timedatectl set-ntp true
swapoff -a || true
umount -R /mnt 2>/dev/null || true

sgdisk --zap-all "$DISK" >/dev/null
sgdisk -n 1:0:+512M -t 1:ef00 -c 1:"EFI"  "$DISK" >/dev/null
sgdisk -n 2:0:0     -t 2:8300 -c 2:"ROOT" "$DISK" >/dev/null
partprobe "$DISK"
udevadm settle
ok "Created EFI (512M) and ROOT partitions"

step "Formatting & mounting"

mkfs.fat -F32 "$EFI_PART" >/dev/null
mkfs.ext4 -F -q "$ROOT_PART"
mount "$ROOT_PART" /mnt
mount --mkdir "$EFI_PART" /mnt/boot/efi
ok "Mounted $ROOT_PART on /mnt and $EFI_PART on /mnt/boot/efi"

# ───────────────────────── Install packages ─────────────────────────
step "Installing base system (this takes a while)"

# Faster downloads
sed -i 's/^#\?ParallelDownloads.*/ParallelDownloads = 10/' /etc/pacman.conf

PACKAGES=(
    base linux linux-firmware sof-firmware base-devel
    grub efibootmgr nano networkmanager
)

# Desktop environments (word splitting on the package lists is intentional)
if (( ${#SELECTED_DES[@]} > 0 )); then
    PACKAGES+=(firefox)
    for key in "${SELECTED_DES[@]}"; do
        # shellcheck disable=SC2206
        PACKAGES+=(${DE_PKGS[$key]})
    done
fi

# Login manager
if [[ "$DM" != "none" ]]; then
    # shellcheck disable=SC2206
    PACKAGES+=(${DM_PKGS[$DM]})
fi

# Install the right CPU microcode automatically
case "$(grep -m1 vendor_id /proc/cpuinfo | awk '{print $3}')" in
    GenuineIntel) PACKAGES+=(intel-ucode); info "Intel CPU detected, adding intel-ucode" ;;
    AuthenticAMD) PACKAGES+=(amd-ucode);   info "AMD CPU detected, adding amd-ucode" ;;
esac

pacstrap -K /mnt "${PACKAGES[@]}"
genfstab -U /mnt >> /mnt/etc/fstab
ok "Base system installed"

# ───────────────────────── Configure system ─────────────────────────
step "Configuring system"

# Config script is quoted so nothing (especially passwords) gets expanded into it
cat > /mnt/root/chroot-setup.sh <<'CHROOT'
#!/usr/bin/env bash
set -euo pipefail

ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
hwclock --systohc

sed -i -E "s/^#\s*($LOCALE)\b/\1/" /etc/locale.gen
locale-gen
echo "LANG=$LOCALE" > /etc/locale.conf

echo "$HOSTNAME" > /etc/hostname

useradd -m -G wheel -s /bin/bash "$USERNAME"
echo "%wheel ALL=(ALL:ALL) ALL" > /etc/sudoers.d/wheel
chmod 440 /etc/sudoers.d/wheel

systemctl enable NetworkManager
if [[ -n "${DM_SERVICE:-}" ]]; then
    systemctl enable "$DM_SERVICE"
fi
CHROOT

arch-chroot /mnt env TIMEZONE="$TIMEZONE" LOCALE="$LOCALE" HOSTNAME="$HOSTNAME" USERNAME="$USERNAME" \
    DM_SERVICE="$DM_SERVICE" bash /root/chroot-setup.sh
rm -f /mnt/root/chroot-setup.sh

# Passwords go in over stdin, never on a command line or in a file
printf 'root:%s\n%s:%s\n' "$ROOT_PASS" "$USERNAME" "$USER_PASS" | arch-chroot /mnt chpasswd
ok "Locale, timezone, user and services configured"

step "Installing bootloader"

arch-chroot /mnt grub-install --target=x86_64-efi --efi-directory=/boot/efi \
    --bootloader-id=GRUB --removable
arch-chroot /mnt grub-mkconfig -o /boot/grub/grub.cfg
ok "GRUB installed"

# ───────────────────────── Done ─────────────────────────
unset USER_PASS USER_PASS_CONFIRM ROOT_PASS ROOT_PASS_CONFIRM

echo ""
printf '%s╔════════════════════════════════════╗%s\n' "$GREEN" "$RESET"
printf '%s║   Installation complete!  🎉       ║%s\n' "$GREEN" "$RESET"
printf '%s╚════════════════════════════════════╝%s\n' "$GREEN" "$RESET"
echo ""

ask "Unmount /mnt and reboot now? [y/N]: "
read -r REBOOT_NOW
if [[ "$REBOOT_NOW" =~ ^[Yy]$ ]]; then
    info "Unmounting and rebooting..."
    umount -R /mnt
    reboot
else
    info "Not rebooting. Run ${BOLD}umount -R /mnt && reboot${RESET} when ready."
fi
