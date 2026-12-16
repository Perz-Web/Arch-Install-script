#!/usr/bin/env bash
# Automatic Arch Linux installer (UEFI, GPT, ext4, GRUB, KDE Plasma + GDM)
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
    printf '%s\n' "$RESET"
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

# ───────────────────────── Confirmation ─────────────────────────
echo ""
printf '%s┌──────────────── Summary ────────────────┐%s\n' "$YELLOW" "$RESET"
printf '  Disk:      %s%s%s\n' "$BOLD" "$DISK" "$RESET"
printf '  Hostname:  %s\n' "$HOSTNAME"
printf '  Timezone:  %s\n' "$TIMEZONE"
printf '  Locale:    %s\n' "$LOCALE"
printf '  User:      %s\n' "$USERNAME"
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
    gdm plasma firefox konsole kate
)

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
systemctl enable gdm
CHROOT

arch-chroot /mnt env TIMEZONE="$TIMEZONE" LOCALE="$LOCALE" HOSTNAME="$HOSTNAME" USERNAME="$USERNAME" \
    bash /root/chroot-setup.sh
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
