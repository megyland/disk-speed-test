// cc linux/mounts_test.c -o build/mounts_test && build/mounts_test
#include "mounts.h"
#include <stdlib.h>

static void expect(const char *folder, const char *where, const char *kind, const char *source) {
    FILE *f = tmpfile();
    if (!f) { perror("tmpfile"); exit(1); }
    fputs("22 1 259:2 / / rw,relatime shared:1 - ext4 /dev/nvme0n1p2 rw\n"
          "not a mount\n"
          "30 22 259:3 / /home rw shared:2 - btrfs /dev/old rw\n"
          "31 22 259:4 / /home rw shared:3 master:1 - xfs /dev/mapper/home rw\n"
          "40 22 8:1 / /media/My\\040Disk rw - exfat /dev/sda1 rw\n"
          "41 40 0:50 / /media/My\\040Disk/ram rw - tmpfs tmpfs rw\n", f);
    rewind(f);
    Mount at = {0};
    find_mount(f, folder, &at);
    fclose(f);
    if (!strcmp(at.where, where) && !strcmp(at.kind, kind) && !strcmp(at.source, source)) return;
    fprintf(stderr, "%s: got %s %s %s\n", folder, at.where, at.kind, at.source);
    exit(1);
}

int main(void) {
    expect("/", "", "ext4", "/dev/nvme0n1p2");
    expect("/homework", "", "ext4", "/dev/nvme0n1p2"); // Only starts like /home.
    expect("/home/me", "/home", "xfs", "/dev/mapper/home"); // Mounted over: the last one counts.
    expect("/media/My Disk", "/media/My Disk", "exfat", "/dev/sda1");
    expect("/media/My Disk/ram/x", "/media/My Disk/ram", "tmpfs", "tmpfs");
    puts("mounts ok");
}
