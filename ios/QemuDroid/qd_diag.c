// qd_diag.c
// iOS 上拿不到设备的崩溃日志时，用这个模块把 App 内 QEMU 的错误输出 / exit() / 信号崩溃
// 全部写进 App 沙盒里的 qd-diag.log，重新打开 App 后可在「控制台」看到上次运行的诊断信息。

#include <unistd.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <stdint.h>
#include <execinfo.h>

static int qd_fd = -1;

static void qd_write(const char *s) {
    if (qd_fd >= 0 && s) {
        ssize_t r = write(qd_fd, s, strlen(s));
        (void)r;
    }
}

static void qd_puthex(uintptr_t v) {
    char buf[20];
    static const char *hex = "0123456789abcdef";
    buf[0] = '0'; buf[1] = 'x';
    int i;
    for (i = 0; i < 16; i++) {
        buf[2 + i] = hex[(v >> ((15 - i) * 4)) & 0xF];
    }
    buf[18] = '\0';
    qd_write(buf);
}

static void qd_putint(int v) {
    char buf[24];
    int i = 0, neg = 0;
    if (v < 0) { neg = 1; v = -v; }
    if (v == 0) { qd_write("0"); return; }
    while (v > 0 && i < 20) { buf[i++] = (char)('0' + (v % 10)); v /= 10; }
    if (neg) buf[i++] = '-';
    char out[24];
    int j = 0;
    while (i > 0) out[j++] = buf[--i];
    out[j] = '\0';
    qd_write(out);
}

static void qd_signal_handler(int sig) {
    qd_write("\n[diag] !!! signal ");
    qd_putint(sig);
    qd_write(" caught; backtrace:\n");
    void *bt[48];
    int n = backtrace(bt, 48);
    for (int i = 0; i < n; i++) {
        qd_write("  #");
        qd_putint(i);
        qd_write(" ");
        qd_puthex((uintptr_t)bt[i]);
        qd_write("\n");
    }
    _exit(128 + sig);
}

// 由 Swift 在启动 QEMU 前调用：打开日志文件，并把 stdout/stderr 重定向进去
void qd_diag_init(const char *path) {
    if (qd_fd >= 0) return;
    qd_fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (qd_fd < 0) return;
    dup2(qd_fd, STDOUT_FILENO);
    dup2(qd_fd, STDERR_FILENO);
    setvbuf(stdout, NULL, _IONBF, 0);
    setvbuf(stderr, NULL, _IONBF, 0);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = qd_signal_handler;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = SA_NODEFER | SA_RESETHAND;
    int sigs[] = { SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGFPE, SIGTRAP, SIGSYS };
    for (unsigned i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++) {
        sigaction(sigs[i], &sa, NULL);
    }
}

// 从 Swift 写一行诊断（心跳 / 内存占用等）
void qd_diag_note(const char *s) {
    if (qd_fd >= 0 && s) {
        ssize_t r = write(qd_fd, s, strlen(s));
        if (r > 0) { ssize_t r2 = write(qd_fd, "\n", 1); (void)r2; }
    }
}

// 覆盖 libc 的 exit / abort：QEMU 参数错误时会直接调 exit(1)，默认会把整个 App 结束掉（表现为闪退）
void exit(int status) {
    qd_write("\n[diag] libc exit(");
    qd_putint(status);
    qd_write(") called from:\n");
    void *bt[32];
    int n = backtrace(bt, 32);
    for (int i = 0; i < n; i++) {
        qd_write("  #");
        qd_putint(i);
        qd_write(" ");
        qd_puthex((uintptr_t)bt[i]);
        qd_write("\n");
    }
    _exit(status);
}

void abort(void) {
    qd_write("\n[diag] libc abort() called\n");
    _exit(134);
}