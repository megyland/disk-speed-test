// Which mount holds a folder, from the lines of /proc/self/mountinfo. Tested by mounts_test.c.
#pragma once
#include <stdio.h>
#include <string.h>

// `where` is empty for the root.
typedef struct { char where[4096], kind[64], source[4096]; } Mount;

// Undoes the \040 escapes of mountinfo.
static void unescape(char *s) {
    char *to = s;
    for (; *s; s++) {
        if (s[0] == '\\' && s[1] >= '0' && s[1] < '8' && s[2] && s[3]) { *to++ = (char)((s[1] - '0') * 64 + (s[2] - '0') * 8 + s[3] - '0'); s += 3; }
        else *to++ = *s;
    }
    *to = 0;
}

// The longest mount point that `full` starts with, and the last of equals.
static void find_mount(FILE *f, const char *full, Mount *at) {
    char line[8192];
    while (fgets(line, sizeof line, f)) {
        char m[4096], k[64], s[4096];
        const char *dash = strstr(line, " - ");
        if (!dash || sscanf(line, "%*s %*s %*s %*s %4095s", m) != 1 || sscanf(dash, " - %63s %4095s", k, s) != 2) continue;
        unescape(m);
        size_t l = strcmp(m, "/") ? strlen(m) : 0;
        if (l < strlen(at->where) || strncmp(full, m, l) || (full[l] && full[l] != '/')) continue;
        strcpy(at->where, l ? m : "");
        strcpy(at->kind, k);
        strcpy(at->source, s);
    }
}
