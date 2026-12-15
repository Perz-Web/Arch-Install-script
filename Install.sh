#!/usr/bin/env bash
set -euo pipefail

lsblk -d -p -n -l -o NAME,SIZE,MODEL
echo ""
echo "Select target drive:"
echo "  1) /dev/nvme0n1"
echo "  2) /dev/sda"
read -rp "Enter choice [1 or 2]: " CHOICE

case "$CHOICE" in
    1)
        DISK="/dev/nvme0n1"
        EFI_PART="${DISK}p1"
        ROOT_PART="${DISK}p2"
        ;;
    2)
        DISK="/dev/sda"
        EFI_PART="${DISK}1"
        ROOT_PART="${DISK}2"
        ;;
    *)
        echo "Invalid choice. Exiting."
        exit 1
        ;;
esac

read -rp "Enter username: " USERNAME
while [[ -z "$USERNAME" ]]; do
    read -rp "Username cannot be empty. Enter username: " USERNAME
done

while true; do
    read -rsp "Enter password for $USERNAME: " USER_PASS
    echo ""
    read -rsp "Confirm password for $USERNAME: " USER_PASS_CONFIRM
    echo ""
    [[ -n "$USER_PASS" && "$USER_PASS" == "$USER_PASS_CONFIRM" ]] && break
    echo "Passwords do not match or are empty. Try again."
done

while true; do
    read -rsp "Enter root password: " ROOT_PASS
    echo ""
    read -rsp "Confirm root password: " ROOT_PASS_CONFIRM
    echo ""
    [[ -n "$ROOT_PASS" && "$ROOT_PASS" == "$ROOT_PASS_CONFIRM" ]] && break
    echo "Passwords do not match or are empty. Try again."
done

read -rp "WARNING: All data on $DISK will be wiped. Continue? [y/N]: " CONFIRM
[[ "$CONFIRM" =~ ^[Yy]$ ]] || exit 1

HOSTNAME="Arch"
TIMEZONE="America/Toronto"
LOCALE="en_CA.UTF-8"

timedatectl set-ntp true

sgdisk --zap-all "$DISK"
sgdisk -n 1:0:+512M -t 1:ef00 -c 1:"EFI" "$DISK"
sgdisk -n 2:0:0     -t 2:8300 -c 2:"ROOT" "$DISK"
partprobe "$DISK"

mkfs.fat -F32 "$EFI_PART"
mkfs.ext4 -F "$ROOT_PART"

mount "$ROOT_PART" /mnt
mount --mkdir "$EFI_PART" /mnt/boot/efi

pacstrap -K /mnt \
    base linux linux-firmware sof-firmware base-devel \
    grub efibootmgr nano networkmanager \
    gdm plasma firefox konsole kate

genfstab -U /mnt >> /mnt/etc/fstab

arch-chroot /mnt /bin/bash <<EOF
set -euo pipefail

ln -sf /usr/share/zoneinfo/$TIMEZONE /etc/localtime
hwclock --systohc

sed -i "s/^#$LOCALE/$LOCALE/" /etc/locale.gen
locale-gen
echo "LANG=$LOCALE" > /etc/locale.conf

echo "$HOSTNAME" > /etc/hostname

echo "root:$ROOT_PASS" | chpasswd
useradd -m -G wheel -s /bin/bash "$USERNAME"
echo "$USERNAME:$USER_PASS" | chpasswd
echo "%wheel ALL=(ALL:ALL) ALL" > /etc/sudoers.d/wheel
chmod 440 /etc/sudoers.d/wheel

systemctl enable NetworkManager
systemctl enable gdm

grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=GRUB
grub-mkconfig -o /boot/grub/grub.cfg
EOF

unset USER_PASS USER_PASS_CONFIRM ROOT_PASS ROOT_PASS_CONFIRM

echo "======================================================"
echo "Installation complete!"
echo "Run: umount -R /mnt && reboot"
echo "======================================================"
