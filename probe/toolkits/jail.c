// Usage: jail [-r path | -w path]... -- cmd [args]. Adds one Landlock layer, then runs cmd.
// Exits 126 instead of running cmd when any step fails.
#define _GNU_SOURCE
#include <fcntl.h>
#include <linux/landlock.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

struct attr { __u64 fs, net, scoped; };

static void die(const char *m) { perror(m); _exit(126); }

int main(int argc, char **argv) {
  long abi = syscall(SYS_landlock_create_ruleset, NULL, 0, LANDLOCK_CREATE_RULESET_VERSION);
  if (argc == 2 && !strcmp(argv[1], "--abi")) { printf("%ld\n", abi); return 0; }
  if (abi < 3) die("landlock abi");
  // ABI 3 knows file rights 0 to 14.
  __u64 all = (1ULL << 15) - 1;
  __u64 ro = 1ULL | 1ULL << 2 | 1ULL << 3;               // execute, read file, read folder
  __u64 file = 1ULL | 1ULL << 1 | 1ULL << 2 | 1ULL << 14; // rights that apply to a single file
  struct attr a = {.fs = all, .scoped = (abi >= 6 && !getenv("JAIL_NO_SCOPE")) ? 3 : 0};
  int rs = syscall(SYS_landlock_create_ruleset, &a, abi >= 6 ? sizeof a : 8, 0);
  if (rs < 0) die("create");
  int i = 1;
  for (; i + 1 < argc && strcmp(argv[i], "--"); i += 2) {
    int fd = open(argv[i + 1], O_PATH | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st)) die(argv[i + 1]);
    struct landlock_path_beneath_attr p = {.allowed_access = argv[i][1] == 'w' ? all : ro, .parent_fd = fd};
    if (!S_ISDIR(st.st_mode)) p.allowed_access &= file;
    if (syscall(SYS_landlock_add_rule, rs, LANDLOCK_RULE_PATH_BENEATH, &p, 0)) die("rule");
    close(fd);
  }
  if (i + 1 >= argc) die("usage");
  if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0)) die("nnp");
  if (syscall(SYS_landlock_restrict_self, rs, 0)) die("restrict");
  close(rs);
  execvp(argv[i + 1], argv + i + 1);
  die("exec");
}
