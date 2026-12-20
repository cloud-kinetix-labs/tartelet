/// The Tart stand-in compiled by `ManualMachineProcessTests`.
enum FakeTartSource {
    static let source = #"""
// A stand-in for Tart used only by ManualMachineProcessTests. State lives under $TART_HOME/vms/<name>/:
// `state` holds running or stopped, `exit-now` makes `run` exit at once, `refuse-shutdown` makes a macOS `exec` fail,
// `guest-exec` makes `exec` run a command the way Tart's guest agent does, with the `guest-bin` stubs as its PATH.
// A Linux request (`exec <name> sh -c ...`) runs in /bin/sh with PATH set to the machine's `guest-bin` stubs only.
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static char path[4096];

static const char *vm(const char *name, const char *file) {
    snprintf(path, sizeof path, "%s/vms/%s%s%s", getenv("TART_HOME"), name, file ? "/" : "", file ? file : "");
    return path;
}

static void write_state(const char *name, const char *state) {
    FILE *f = fopen(vm(name, "state"), "w");
    if (f) { fputs(state, f); fclose(f); }
}

static int is_running(const char *name) {
    char buffer[16] = {0};
    FILE *f = fopen(vm(name, "state"), "r");
    if (!f) return 0;
    fgets(buffer, sizeof buffer, f);
    fclose(f);
    return strcmp(buffer, "running") == 0;
}

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    const char *command = argv[1];
    if (strcmp(command, "run") == 0 && argc > 2 && strcmp(argv[2], "--help") == 0) {
        puts("  --no-clipboard          Disable clipboard sharing between host and guest.");
        return 0;
    }
    if (strcmp(command, "run") == 0) {
        const char *name = argv[argc - 1];
        if (access(vm(name, "exit-now"), F_OK) == 0) return 3;
        int config = open(vm(name, "config.json"), O_RDONLY);
        write_state(name, "running");
        while (is_running(name)) usleep(50000);
        close(config);
        return 0;
    }
    if (strcmp(command, "exec") == 0 && argc > 3) {
        // What Tart says of a VM it cannot run a command in. A VM marked `guest-exec` then runs the command the way Tart's
        // guest agent does: no shell, the guest's `guest-bin` stubs as its PATH, and standard input only for `-i`.
        // `tar-fails` makes a guest `tar -xf` or `-cf` exit 1, as a stopped VM or a full disk would.
        // `tar-hangs` makes that same `tar` wait and writes its pid to `tar-hanging`.
        // `stop-on-tar` stops the VM when that `tar` is asked, as a VM that dies just before unpack.
        // `stop-on-mv` stops the VM when `/bin/mv` is asked, before that move runs.
        // `missing-on-mv` reports the VM gone when that `mv` is asked, before it runs.
        // `agent-away-on-mv` and `agent-silent-on-mv` make the agent refuse that `mv` and stay away.
        // `fail-place-stop-after-restore` lets the first `mv` run, fails the second, then stops the VM after the restore `mv`.
        // `mv-hangs` lets the first guest `mv` finish, then waits and writes its pid to `mv-hanging`.
        // Every guest `/bin/mv` is logged to `mv-log`. On the first one only: `away-after-mv` and `silent-after-mv` run it and
        // then report the agent's connect message or exit 125, with `then-away` keeping the agent away afterwards.
        // `odd-refusal-on-mv` refuses it with a message Tartelet does not know and keeps the agent away.
        // On the second one: `away-after-place` runs it and then reports the connect message, `hang-after-place` runs it,
        // then waits and writes its pid to `mv-hanging`.
        // `mv-lands-late` waits without running it and writes its pid to `mv-hanging`; the move then lands just before the
        // next guest `rm` or `rmdir`, as a cancelled move the guest finishes later.
        // `agent-silent` and `agent-away` are an agent that cannot start the command and one that does not answer.
        static char guest[4096];
        int interactive = strcmp(argv[2], "-i") == 0;
        int a = interactive ? 3 : 2;
        const char *name = argv[a];
        if (access(vm(name, "config.json"), F_OK) != 0 && access(vm(name, "state"), F_OK) != 0) { fprintf(stderr, "the specified VM \"%s\" does not exist\n", name); return 2; }
        if (access(vm(name, "guest-exec"), F_OK) == 0) {
            if (access(vm(name, "agent-silent"), F_OK) == 0) return 125;
            if (access(vm(name, "agent-away"), F_OK) == 0) {
                fputs("Failed to connect to the VM using its control socket: code = -1, is the Tart Guest Agent running?\n", stderr);
                return 1;
            }
        }
        if (!is_running(name)) { fprintf(stderr, "VM \"%s\" is not running\n", name); return 2; }
        if (access(vm(name, "guest-exec"), F_OK) == 0) {
            if (!interactive) { int none = open("/dev/null", O_RDONLY); dup2(none, 0); close(none); }
            if (access(vm(name, "tar-fails"), F_OK) == 0) {
                for (int i = a + 1; i < argc; i++) {
                    if (strcmp(argv[i], "-xf") == 0 || strcmp(argv[i], "-cf") == 0) { fputs("tar: simulated failure\n", stderr); return 1; }
                }
            }
            if (access(vm(name, "stop-on-tar"), F_OK) == 0) {
                for (int i = a + 1; i < argc; i++) {
                    if (strcmp(argv[i], "-xf") == 0 || strcmp(argv[i], "-cf") == 0) {
                        write_state(name, "stopped");
                        fprintf(stderr, "VM \"%s\" is not running\n", name);
                        return 2;
                    }
                }
            }
            int first_mv = 0, second_mv = 0;
            if (strcmp(argv[a + 1], "/bin/mv") == 0) {
                int logged = 0, c;
                FILE *log = fopen(vm(name, "mv-log"), "r");
                if (log) { while ((c = fgetc(log)) != EOF) logged += c == '\n'; fclose(log); }
                first_mv = logged == 0;
                second_mv = logged == 1;
                log = fopen(vm(name, "mv-log"), "a");
                if (log) {
                    for (int i = a + 2; i < argc; i++) fprintf(log, "%s%s", argv[i], i + 1 < argc ? " " : "\n");
                    fclose(log);
                }
            }
            if (first_mv && access(vm(name, "odd-refusal-on-mv"), F_OK) == 0) {
                FILE *away = fopen(vm(name, "agent-away"), "w");
                if (away) fclose(away);
                fputs("Error: simulated Tart refusal\n", stderr);
                return 1;
            }
            int silent_after = first_mv && access(vm(name, "silent-after-mv"), F_OK) == 0;
            if (silent_after || (first_mv && access(vm(name, "away-after-mv"), F_OK) == 0)) {
                pid_t child = fork();
                if (child == 0) { execvp(argv[a + 1], argv + a + 1); _exit(125); }
                int status = 0;
                if (child > 0) waitpid(child, &status, 0);
                if (access(vm(name, "then-away"), F_OK) == 0) {
                    FILE *away = fopen(vm(name, "agent-away"), "w");
                    if (away) fclose(away);
                }
                if (silent_after) return 125;
                fputs("Failed to connect to the VM using its control socket: code = -1, is the Tart Guest Agent running?\n", stderr);
                return 1;
            }
            int hang_after_place = second_mv && access(vm(name, "hang-after-place"), F_OK) == 0;
            if (hang_after_place || (second_mv && access(vm(name, "away-after-place"), F_OK) == 0)) {
                pid_t child = fork();
                if (child == 0) { execvp(argv[a + 1], argv + a + 1); _exit(125); }
                int status = 0;
                if (child > 0) waitpid(child, &status, 0);
                if (hang_after_place) {
                    FILE *hanging = fopen(vm(name, "mv-hanging"), "w");
                    if (hanging) { fprintf(hanging, "%d\n", getpid()); fclose(hanging); }
                    sleep(20);
                    return 0;
                }
                fputs("Failed to connect to the VM using its control socket: code = -1, is the Tart Guest Agent running?\n", stderr);
                return 1;
            }
            if (first_mv && access(vm(name, "mv-lands-late"), F_OK) == 0) {
                FILE *late = fopen(vm(name, "late-mv"), "w");
                if (late) { fprintf(late, "%s\n%s\n", argv[argc - 2], argv[argc - 1]); fclose(late); }
                FILE *hanging = fopen(vm(name, "mv-hanging"), "w");
                if (hanging) { fprintf(hanging, "%d\n", getpid()); fclose(hanging); }
                sleep(20);
                return 1;
            }
            if (strcmp(argv[a + 1], "/bin/rm") == 0 || strcmp(argv[a + 1], "/bin/rmdir") == 0) {
                FILE *late = fopen(vm(name, "late-mv"), "r");
                if (late) {
                    static char from[4096], to[4096];
                    if (fgets(from, sizeof from, late) && fgets(to, sizeof to, late)) {
                        from[strcspn(from, "\n")] = 0;
                        to[strcspn(to, "\n")] = 0;
                        rename(from, to);
                    }
                    fclose(late);
                    unlink(vm(name, "late-mv"));
                }
            }
            if (access(vm(name, "stop-on-mv"), F_OK) == 0 && strcmp(argv[a + 1], "/bin/mv") == 0) {
                write_state(name, "stopped");
                fprintf(stderr, "VM \"%s\" is not running\n", name);
                return 2;
            }
            if (access(vm(name, "missing-on-mv"), F_OK) == 0 && strcmp(argv[a + 1], "/bin/mv") == 0) {
                unlink(vm(name, "config.json"));
                unlink(vm(name, "state"));
                fprintf(stderr, "the specified VM \"%s\" does not exist\n", name);
                return 2;
            }
            if (access(vm(name, "agent-away-on-mv"), F_OK) == 0 && strcmp(argv[a + 1], "/bin/mv") == 0) {
                FILE *away = fopen(vm(name, "agent-away"), "w");
                if (away) fclose(away);
                fputs("Failed to connect to the VM using its control socket: code = -1, is the Tart Guest Agent running?\n", stderr);
                return 1;
            }
            if (access(vm(name, "agent-silent-on-mv"), F_OK) == 0 && strcmp(argv[a + 1], "/bin/mv") == 0) {
                FILE *silent = fopen(vm(name, "agent-silent"), "w");
                if (silent) fclose(silent);
                return 125;
            }
            if (access(vm(name, "fail-place-stop-after-restore"), F_OK) == 0 && strcmp(argv[a + 1], "/bin/mv") == 0) {
                int n = 0;
                FILE *count = fopen(vm(name, "mv-count"), "r");
                if (count) { if (fscanf(count, "%d", &n) != 1) n = 0; fclose(count); }
                n++;
                count = fopen(vm(name, "mv-count"), "w");
                if (count) { fprintf(count, "%d\n", n); fclose(count); }
                if (n == 2) { fputs("mv: simulated place failure\n", stderr); return 1; }
                pid_t child = fork();
                if (child == 0) { execvp(argv[a + 1], argv + a + 1); _exit(125); }
                int status = 0;
                if (child > 0) waitpid(child, &status, 0);
                if (n >= 3) write_state(name, "stopped");
                return child > 0 && WIFEXITED(status) ? WEXITSTATUS(status) : 1;
            }
            if (access(vm(name, "tar-hangs"), F_OK) == 0) {
                for (int i = a + 1; i < argc; i++) {
                    if (strcmp(argv[i], "-xf") == 0 || strcmp(argv[i], "-cf") == 0) {
                        FILE *hanging = fopen(vm(name, "tar-hanging"), "w");
                        if (hanging) { fprintf(hanging, "%d\n", getpid()); fclose(hanging); }
                        sleep(20);
                        return 1;
                    }
                }
            }
            if (access(vm(name, "mv-hangs"), F_OK) == 0 && strcmp(argv[a + 1], "/bin/mv") == 0
                && access(vm(name, "mv-hanging"), F_OK) != 0) {
                pid_t child = fork();
                if (child == 0) { execvp(argv[a + 1], argv + a + 1); _exit(125); }
                int status = 0;
                if (child > 0) waitpid(child, &status, 0);
                FILE *hanging = fopen(vm(name, "mv-hanging"), "w");
                if (hanging) { fprintf(hanging, "%d\n", getpid()); fclose(hanging); }
                sleep(20);
                return child > 0 && WIFEXITED(status) ? WEXITSTATUS(status) : 1;
            }
            snprintf(guest, sizeof guest, "%s", vm(name, NULL));
            setenv("GUEST", guest, 1);
            setenv("PATH", vm(name, "guest-bin"), 1);
            unsetenv("ENV");
            unsetenv("BASH_ENV");
            execvp(argv[a + 1], argv + a + 1);
            return 125;
        }
    }
    if (strcmp(command, "exec") == 0 && argc > 3 && strcmp(argv[3], "sh") == 0) {
        static char guest[4096];
        snprintf(guest, sizeof guest, "%s", vm(argv[2], NULL));
        setenv("GUEST", guest, 1);
        setenv("PATH", vm(argv[2], "guest-bin"), 1);
        unsetenv("ENV");
        unsetenv("BASH_ENV");
        execv("/bin/sh", argv + 3);
        return 127;
    }
    if (strcmp(command, "exec") == 0 && argc > 2) {
        if (access(vm(argv[2], "refuse-shutdown"), F_OK) == 0) return 1;
        write_state(argv[2], "stopped");
        return 0;
    }
    if (strcmp(command, "clone") == 0 && argc > 3) {
        mkdir(vm(argv[3], NULL), 0755);
        FILE *f = fopen(vm(argv[3], "config.json"), "w");
        if (f) { fputs("{}", f); fclose(f); }
        return 0;
    }
    if (strcmp(command, "get") == 0) {
        puts("{\"OS\":\"linux\",\"CPU\":2,\"Memory\":2048}");
        return 0;
    }
    if (strcmp(command, "ip") == 0 && argc > 2) {
        if (!is_running(argv[2])) { fprintf(stderr, "VM \"%s\" is not running\n", argv[2]); return 1; }
        FILE *f = fopen(vm(argv[2], "ip"), "r");
        if (!f) return 1;
        char address[128] = {0};
        if (!fgets(address, sizeof address, f)) { fclose(f); return 1; }
        fclose(f);
        fputs(address, stdout);
        return 0;
    }
    if (strcmp(command, "list") == 0) {
        DIR *dir = opendir(vm("", NULL));
        if (!dir) return 1;
        struct dirent *entry;
        int first = 1;
        printf("[");
        while ((entry = readdir(dir))) {
            if (entry->d_name[0] == '.') continue;
            printf("%s{\"Name\":\"%s\",\"State\":\"%s\"}", first ? "" : ",", entry->d_name, is_running(entry->d_name) ? "running" : "stopped");
            first = 0;
        }
        printf("]\n");
        closedir(dir);
        return 0;
    }
    return 2;
}
"""#
}
