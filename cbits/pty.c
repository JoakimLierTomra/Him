#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/types.h>
#include <termios.h>
#include <unistd.h>

extern char **environ;

/* Start a program on a new pseudo-terminal (the on-board terminal, ADR
 * terminal). Everything the child needs is prepared by the caller: after
 * fork it only makes async-signal-safe calls before exec (the parent is a
 * multi-threaded runtime). Returns the child's pid and puts the master's
 * fd (close-on-exec) in *master, or returns -1 with errno set. */
int him_pty_spawn(const char *path, char *const argv[], char *const envp[],
                  const char *dir, int rows, int cols, int *master)
{
    int m = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC);
    if (m < 0)
        return -1;
    if (grantpt(m) < 0 || unlockpt(m) < 0) {
        int e = errno;
        close(m);
        errno = e;
        return -1;
    }
    char name[256];
    if (ptsname_r(m, name, sizeof name) != 0) {
        int e = errno;
        close(m);
        errno = e;
        return -1;
    }
    struct winsize ws;
    memset(&ws, 0, sizeof ws);
    ws.ws_row = rows;
    ws.ws_col = cols;
    ioctl(m, TIOCSWINSZ, &ws);
    long maxfd = sysconf(_SC_OPEN_MAX);
    if (maxfd < 0 || maxfd > 65536)
        maxfd = 65536;

    pid_t pid = fork();
    if (pid < 0) {
        int e = errno;
        close(m);
        errno = e;
        return -1;
    }
    if (pid == 0) {
        sigset_t none;
        sigemptyset(&none);
        sigprocmask(SIG_SETMASK, &none, NULL);
        for (int s = 1; s < NSIG; s++)
            signal(s, SIG_DFL);
        setsid();
        int s = open(name, O_RDWR);
        if (s < 0)
            _exit(127);
        ioctl(s, TIOCSCTTY, 0);
        dup2(s, 0);
        dup2(s, 1);
        dup2(s, 2);
        for (long fd = 3; fd < maxfd; fd++)
            close(fd);
        if (dir && *dir)
            if (chdir(dir) != 0) { /* stay where we are */ }
        if (strchr(path, '/'))
            execve(path, argv, envp);
        else {
            environ = (char **)envp;
            execvp(path, argv);
        }
        _exit(127);
    }
    *master = m;
    return pid;
}

int him_pty_resize(int fd, int rows, int cols)
{
    struct winsize ws;
    memset(&ws, 0, sizeof ws);
    ws.ws_row = rows;
    ws.ws_col = cols;
    return ioctl(fd, TIOCSWINSZ, &ws);
}
