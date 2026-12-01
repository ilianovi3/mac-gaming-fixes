// ntdll_chromium.c — takes the place of the unix side of Wine's ntdll (lib/wine/x86_64-unix/ntdll.so)
// and re-exports the real one (ntdll_real.so), so it runs inside every Wine process from its first moment.
//
// Chromium draws through a separate GPU process that presents into the main process's window. Wine's
// Mac driver has no window data for a window of another process, and D3DMetal dereferences it anyway
// (WineSwapchainCallbacks::InitializeForHWND in libd3dshared.dylib): the GPU process dies with an access
// violation three times, Chromium gives up on it, and the window stays empty under its title bar. That
// is every NW.js game (RPG Maker MV/MZ), every Electron app, Chrome and Edge.
//
// Fix: when a Chromium main process starts, add --in-process-gpu to its command line, so the GPU work
// runs on a thread of the process that owns the window. --no-sandbox goes with it: Chromium's sandbox
// does not start renderers under Wine (Edge shows its toolbar and no page). Steam passes the same two
// switches to its own Chromium for the same reason.
//
// How: the command line lives in the process parameters, which the unix side builds before any Windows
// code runs. Every server call reads its reply with read(), so read() is rebound in the real ntdll; the
// first call that finds the parameters in place rewrites them, long before the program looks at them.
// A 32-bit program is covered by the same rewrite: Wine makes its copy of the parameters from these
// later (checked on CrossOver 26: a 32-bit cmd.exe sees the switches).
//
// A Chromium main process is: no --type= switch (children have one), and icudtl.dat next to the program
// or in a version directory beside it (Chrome, Edge).
//
// env: MGF_CHROMIUM_LOG  file that gets one line per process the switches were added to
//
// build: make payload (links with -reexport_library against a stub named ntdll_real.so; on the user's
//        machine that name is an untouched copy of the real library)
#include <dirent.h>
#include <dlfcn.h>
#include <limits.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef uint16_t WCHAR;
// UNICODE_STRING as 64-bit Windows lays it out; lengths are in bytes.
struct ustr { uint16_t len, max; uint32_t pad; uint64_t buf; };

static const char *const switches[] = {"--in-process-gpu", "--no-sandbox"};

static void *(*current_teb)(void);
// NtAllocateVirtualMemory as the unix side exports it: the host calling convention, not the Windows one.
static int32_t (*allocate)(void *process, void **address, uintptr_t zero_bits, size_t *size, uint32_t type, uint32_t protect);
static atomic_int done;

static int contains(const WCHAR *text, size_t chars, const char *needle) {
    size_t n = strlen(needle);
    for (size_t i = 0; i + n <= chars; i++) {
        size_t j = 0;
        while (j < n && text[i + j] == (WCHAR)needle[j]) j++;
        if (j == n) return 1;
    }
    return 0;
}

static int exists(const char *dir, const char *sub, const char *name) {
    char path[PATH_MAX];
    return snprintf(path, sizeof path, "%s/%s/%s", dir, sub, name) < (int)sizeof path && access(path, F_OK) == 0;
}

/// `C:\dir\app.exe` -> the directory of app.exe on the Mac, through the bottle's drive links. 0 when it does not fit.
static int unix_dir(const WCHAR *image, size_t chars, char *out, size_t size) {
    const char *prefix = getenv("WINEPREFIX");
    if (!prefix || chars < 4 || image[1] != ':' || image[2] != '\\' || image[0] > 'z') return 0;
    int n = snprintf(out, size, "%s/dosdevices/%c:", prefix, image[0] | 0x20);
    if (n < 0 || (size_t)n >= size) return 0;
    size_t slash = 0;
    for (size_t i = 2; i < chars; i++) {
        uint32_t c = image[i];
        if (c >= 0xd800 && c < 0xdc00 && i + 1 < chars) c = 0x10000 + ((c - 0xd800) << 10) + (image[++i] - 0xdc00);
        if ((size_t)n + 5 > size) return 0;
        if (c == '\\') { slash = n; out[n++] = '/'; }
        else if (c < 0x80) out[n++] = c;
        else if (c < 0x800) { out[n++] = 0xc0 | c >> 6; out[n++] = 0x80 | (c & 0x3f); }
        else if (c < 0x10000) { out[n++] = 0xe0 | c >> 12; out[n++] = 0x80 | (c >> 6 & 0x3f); out[n++] = 0x80 | (c & 0x3f); }
        else { out[n++] = 0xf0 | c >> 18; out[n++] = 0x80 | (c >> 12 & 0x3f); out[n++] = 0x80 | (c >> 6 & 0x3f); out[n++] = 0x80 | (c & 0x3f); }
    }
    out[slash] = 0;
    return 1;
}

/// Chromium ships its ICU data as icudtl.dat: next to the program (NW.js, Electron, CEF), or in a
/// version directory beside it (Chrome and Edge: Application\msedge.exe, Application\155.0.1.2\icudtl.dat).
static int is_chromium(const char *dir) {
    if (exists(dir, ".", "icudtl.dat")) return 1;
    DIR *d = opendir(dir);
    if (!d) return 0;
    int found = 0;
    for (struct dirent *e; !found && (e = readdir(d));)
        found = e->d_name[0] >= '0' && e->d_name[0] <= '9' && exists(dir, e->d_name, "icudtl.dat");
    closedir(d);
    return found;
}

/// Room for `chars` characters and a terminator in memory Wine knows about.
static WCHAR *room(size_t chars) {
    void *address = NULL;
    size_t size = (chars + 1) * sizeof(WCHAR);
    if (allocate((void *)~(uintptr_t)0, &address, 0, &size, 0x3000 /* MEM_COMMIT | MEM_RESERVE */, 4 /* PAGE_READWRITE */)) return NULL;
    return address;
}

// Never inlined: read() runs on Wine's small unix-side stacks, and the path buffers here must not land in its frame.
__attribute__((noinline)) static void patch(void) {
    char *teb = current_teb ? current_teb() : NULL;
    // Before Wine sets its thread up the slot holds something else: a TEB points at itself at 0x30.
    if (!teb || *(char **)(teb + 0x30) != teb) return;
    char *peb = *(char **)(teb + 0x60);
    char *params = peb ? *(char **)(peb + 0x20) : NULL;
    if (!params || atomic_exchange(&done, 1)) return;

    struct ustr *image = (void *)(params + 0x60), *cmd = (void *)(params + 0x70);
    const WCHAR *line = (const WCHAR *)(uintptr_t)cmd->buf;
    size_t chars = cmd->len / sizeof(WCHAR);
    char dir[PATH_MAX];
    if (!line || !image->buf || contains(line, chars, "--type=")) return;
    if (!unix_dir((const WCHAR *)(uintptr_t)image->buf, image->len / sizeof(WCHAR), dir, sizeof dir) || !is_chromium(dir)) return;

    size_t count = sizeof switches / sizeof switches[0], n = chars;
    for (size_t i = 0; i < count; i++)
        if (!contains(line, chars, switches[i])) n += 1 + strlen(switches[i]);
    if (n == chars || n > 32766) return;  // a UNICODE_STRING holds at most 65534 bytes
    WCHAR *wide = room(n);
    if (!wide) return;
    memcpy(wide, line, chars * sizeof(WCHAR));
    WCHAR *end = wide + chars;
    for (size_t i = 0; i < count; i++) {
        if (contains(line, chars, switches[i])) continue;
        *end++ = ' ';
        for (const char *c = switches[i]; *c; c++) *end++ = *c;
    }
    *end = 0;
    cmd->buf = (uintptr_t)wide;
    cmd->len = n * sizeof(WCHAR);
    cmd->max = (n + 1) * sizeof(WCHAR);

    const char *log = getenv("MGF_CHROMIUM_LOG");
    FILE *f = log && *log ? fopen(log, "a") : NULL;
    if (f) {
        fprintf(f, "%d %s\n", getpid(), dir);
        fclose(f);
    }
}

static ssize_t hooked_read(int fd, void *buffer, size_t size) {
    if (!done) patch();
    return read(fd, buffer, size);
}

/// Points every import slot of `name` in the image at `replacement` (what dyld would have bound to libc).
static void rebind(const struct mach_header_64 *header, const char *name, void *replacement) {
    if (header->magic != MH_MAGIC_64) return;
    const struct segment_command_64 *text = NULL, *linkedit = NULL;
    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;
    const struct load_command *command = (const void *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
        const struct segment_command_64 *segment = (const void *)command;
        if (command->cmd == LC_SEGMENT_64 && !strcmp(segment->segname, "__TEXT")) text = segment;
        if (command->cmd == LC_SEGMENT_64 && !strcmp(segment->segname, "__LINKEDIT")) linkedit = segment;
        if (command->cmd == LC_SYMTAB) symtab = (const void *)command;
        if (command->cmd == LC_DYSYMTAB) dysymtab = (const void *)command;
    }
    if (!text || !linkedit || !symtab || !dysymtab) return;
    intptr_t slide = (intptr_t)header - (intptr_t)text->vmaddr;
    const char *base = (const char *)(slide + linkedit->vmaddr - linkedit->fileoff);
    const struct nlist_64 *symbols = (const void *)(base + symtab->symoff);
    const char *strings = base + symtab->stroff;
    const uint32_t *indirect = (const void *)(base + dysymtab->indirectsymoff);

    command = (const void *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
        const struct segment_command_64 *segment = (const void *)command;
        if (command->cmd != LC_SEGMENT_64 || strncmp(segment->segname, "__DATA", 6)) continue;
        const struct section_64 *section = (const void *)(segment + 1);
        for (uint32_t s = 0; s < segment->nsects; s++, section++) {
            uint32_t type = section->flags & SECTION_TYPE;
            if (type != S_LAZY_SYMBOL_POINTERS && type != S_NON_LAZY_SYMBOL_POINTERS) continue;
            void **slots = (void **)(slide + section->addr);
            for (uint64_t j = 0; j < section->size / sizeof(void *); j++) {
                uint32_t index = indirect[section->reserved1 + j];
                if (index & (INDIRECT_SYMBOL_ABS | INDIRECT_SYMBOL_LOCAL) || index >= symtab->nsyms) continue;
                if (strcmp(strings + symbols[index].n_un.n_strx, name)) continue;
                // __DATA_CONST is read-only once dyld is done with it
                if (vm_protect(mach_task_self(), (vm_address_t)&slots[j], sizeof(void *), 0, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY)) continue;
                slots[j] = replacement;
            }
        }
    }
}

__attribute__((constructor)) static void install(void) {
    Dl_info self, real;
    char path[PATH_MAX];
    if (!dladdr(install, &self) || !self.dli_fname) return;
    const char *slash = strrchr(self.dli_fname, '/');
    if (!slash || snprintf(path, sizeof path, "%.*s/ntdll_real.so", (int)(slash - self.dli_fname), self.dli_fname) >= (int)sizeof path) return;
    void *ntdll = dlopen(path, RTLD_NOLOAD | RTLD_NOW);  // already loaded: this library re-exports it
    if (!ntdll) return;
    current_teb = dlsym(ntdll, "NtCurrentTeb");
    allocate = dlsym(ntdll, "NtAllocateVirtualMemory");
    // Anything missing: leave Wine exactly as it is.
    if (!current_teb || !allocate || !dladdr(current_teb, &real)) { current_teb = NULL; return; }
    rebind(real.dli_fbase, "_read", hooked_read);
}
