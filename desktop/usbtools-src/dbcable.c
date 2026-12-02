/*
 * dbcable: copies files into / out of Da Barre's folder on an iPhone over USB
 * (On My iPhone > Da Barre), using libimobiledevice's house_arrest + AFC services.
 *
 *   dbcable -u <udid> <bundle-id> check
 *   dbcable -u <udid> <bundle-id> mkdir <remote-dir>
 *   dbcable -u <udid> <bundle-id> put <local-file> <remote-file>     (prints "PROGRESS <done> <total>")
 *   dbcable -u <udid> <bundle-id> get <remote-file> <local-file>
 *
 * Prints "OK" on success, or "ERROR <code>: <message>" and exits non-zero.
 * Codes: NODEVICE, TRUST, NOAPP, IO
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#ifdef _WIN32
#include <windows.h>
#endif
#include <libimobiledevice/libimobiledevice.h>
#include <libimobiledevice/lockdown.h>
#include <libimobiledevice/house_arrest.h>
#include <libimobiledevice/afc.h>
#include <plist/plist.h>

static FILE *open_local(const char *path, const char *mode) {
#ifdef _WIN32
    wchar_t wp[4096], wm[8];
    if (!MultiByteToWideChar(CP_UTF8, 0, path, -1, wp, 4096)) return NULL;
    MultiByteToWideChar(CP_UTF8, 0, mode, -1, wm, 8);
    return _wfopen(wp, wm);
#else
    return fopen(path, mode);
#endif
}

static int fail(const char *code, const char *msg) { printf("ERROR %s: %s\n", code, msg); fflush(stdout); return 1; }

int main(int argc, char **argv) {
#ifdef _WIN32
    /* UTF-8 arguments */
    int wargc; LPWSTR *wargv = CommandLineToArgvW(GetCommandLineW(), &wargc);
    char **uargv = calloc(wargc + 1, sizeof(char *));
    for (int i = 0; i < wargc; i++) {
        int n = WideCharToMultiByte(CP_UTF8, 0, wargv[i], -1, NULL, 0, NULL, NULL);
        uargv[i] = malloc(n); WideCharToMultiByte(CP_UTF8, 0, wargv[i], -1, uargv[i], n, NULL, NULL);
    }
    argc = wargc; argv = uargv;
#endif
    if (argc < 5 || strcmp(argv[1], "-u") != 0) {
        fprintf(stderr, "usage: dbcable -u <udid> <bundle-id> check|mkdir|put|get ...\n");
        return 2;
    }
    const char *udid = argv[2], *bundle = argv[3], *cmd = argv[4];

    idevice_t dev = NULL;
    if (idevice_new_with_options(&dev, udid, IDEVICE_LOOKUP_USBMUX) != IDEVICE_E_SUCCESS)
        return fail("NODEVICE", "iPhone not found. Plug it in and unlock it.");

    lockdownd_client_t lc = NULL;
    lockdownd_error_t le = lockdownd_client_new_with_handshake(dev, &lc, "dabarre");
    if (le != LOCKDOWN_E_SUCCESS) {
        idevice_free(dev);
        if (le == LOCKDOWN_E_PASSWORD_PROTECTED) return fail("TRUST", "Unlock your iPhone and try again.");
        return fail("TRUST", "Tap Trust on your iPhone (and enter your passcode), then try again.");
    }
    lockdownd_service_descriptor_t svc = NULL;
    if (lockdownd_start_service(lc, HOUSE_ARREST_SERVICE_NAME, &svc) != LOCKDOWN_E_SUCCESS || !svc) {
        lockdownd_client_free(lc); idevice_free(dev);
        return fail("TRUST", "Your iPhone didn't allow the connection. Unlock it and tap Trust.");
    }
    lockdownd_client_free(lc);

    house_arrest_client_t ha = NULL;
    if (house_arrest_client_new(dev, svc, &ha) != HOUSE_ARREST_E_SUCCESS) {
        lockdownd_service_descriptor_free(svc); idevice_free(dev);
        return fail("IO", "Couldn't open the app's folder.");
    }
    lockdownd_service_descriptor_free(svc);
    if (house_arrest_send_command(ha, "VendDocuments", bundle) != HOUSE_ARREST_E_SUCCESS) {
        house_arrest_client_free(ha); idevice_free(dev);
        return fail("IO", "Couldn't ask for Da Barre's folder.");
    }
    plist_t res = NULL;
    house_arrest_get_result(ha, &res);
    if (res) {
        plist_t err = plist_dict_get_item(res, "Error");
        if (err) {
            plist_free(res); house_arrest_client_free(ha); idevice_free(dev);
            return fail("NOAPP", "Da Barre isn't installed on this iPhone (or hasn't been opened yet).");
        }
        plist_free(res);
    }
    afc_client_t afc = NULL;
    if (afc_client_new_from_house_arrest_client(ha, &afc) != AFC_E_SUCCESS) {
        house_arrest_client_free(ha); idevice_free(dev);
        return fail("IO", "Couldn't open Da Barre's folder.");
    }

    int rc = 0;
    if (!strcmp(cmd, "check")) {
        char **list = NULL;
        if (afc_read_directory(afc, "/", &list) != AFC_E_SUCCESS) rc = fail("IO", "Couldn't read Da Barre's folder.");
        else { afc_dictionary_free(list); printf("OK\n"); }
    } else if (!strcmp(cmd, "mkdir") && argc > 5) {
        afc_make_directory(afc, argv[5]);
        printf("OK\n");
    } else if (!strcmp(cmd, "put") && argc > 6) {
        FILE *f = open_local(argv[5], "rb");
        if (!f) rc = fail("IO", "Couldn't read the file on this PC.");
        else {
            _fseeki64(f, 0, SEEK_END); int64_t total = _ftelli64(f); _fseeki64(f, 0, SEEK_SET);
            char tmp[2048]; snprintf(tmp, sizeof tmp, "%s.part", argv[6]);
            uint64_t h = 0;
            if (afc_file_open(afc, tmp, AFC_FOPEN_WRONLY, &h) != AFC_E_SUCCESS) rc = fail("IO", "Couldn't create the file on the iPhone.");
            else {
                const size_t CH = 1 << 20; char *buf = malloc(CH); int64_t done = 0; size_t n; int last = -1;
                while ((n = fread(buf, 1, CH, f)) > 0) {
                    size_t off = 0;
                    while (off < n) {
                        uint32_t w = 0;
                        if (afc_file_write(afc, h, buf + off, (uint32_t)(n - off), &w) != AFC_E_SUCCESS || w == 0) { rc = fail("IO", "The copy stopped. Check the cable and try again."); break; }
                        off += w;
                    }
                    if (rc) break;
                    done += n;
                    int pct = total ? (int)(done * 100 / total) : 100;
                    if (pct != last) { printf("PROGRESS %lld %lld\n", (long long)done, (long long)total); fflush(stdout); last = pct; }
                }
                free(buf);
                afc_file_close(afc, h);
                /* only appears under its real name once complete, so the iPhone never imports half a file */
                if (!rc) { afc_remove_path(afc, argv[6]); if (afc_rename_path(afc, tmp, argv[6]) != AFC_E_SUCCESS) rc = fail("IO", "Couldn't finish the file on the iPhone."); else printf("OK\n"); }
                else afc_remove_path(afc, tmp);
            }
            fclose(f);
        }
    } else if (!strcmp(cmd, "get") && argc > 6) {
        uint64_t h = 0;
        if (afc_file_open(afc, argv[5], AFC_FOPEN_RDONLY, &h) != AFC_E_SUCCESS) rc = fail("IO", "Not found on the iPhone.");
        else {
            FILE *f = open_local(argv[6], "wb");
            if (!f) rc = fail("IO", "Couldn't write on this PC.");
            else {
                char *buf = malloc(1 << 20); uint32_t r = 0;
                while (afc_file_read(afc, h, buf, 1 << 20, &r) == AFC_E_SUCCESS && r > 0) fwrite(buf, 1, r, f);
                free(buf); fclose(f); printf("OK\n");
            }
            afc_file_close(afc, h);
        }
    } else {
        rc = fail("IO", "Unknown command.");
    }
    fflush(stdout);
    afc_client_free(afc);
    house_arrest_client_free(ha);
    idevice_free(dev);
    return rc;
}
