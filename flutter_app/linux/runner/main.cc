#include "my_application.h"

#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <vector>

// Static marker for MCP binary discovery tools (matches maprisma-launcher).
static const char* kMcpHint = "maprisma-mail-mcp";

static int exec_mcp(int argc, char** argv) {
  char self[PATH_MAX];
  ssize_t n = readlink("/proc/self/exe", self, sizeof(self) - 1);
  if (n <= 0 || static_cast<size_t>(n) >= sizeof(self) - 1) {
    fprintf(stderr, "maprisma-mail: cannot locate %s\n", kMcpHint);
    return 1;
  }
  self[n] = '\0';
  char* slash = strrchr(self, '/');
  if (slash != nullptr) *slash = '\0';

  char target[PATH_MAX];
  int wrote = snprintf(target, sizeof(target), "%s/bin/maprisma-mail-mcp", self);
  if (wrote <= 0 || static_cast<size_t>(wrote) >= sizeof(target)) {
    fprintf(stderr, "maprisma-mail: MCP binary path too long\n");
    return 1;
  }

  std::vector<char*> args;
  args.push_back(target);
  for (int i = 2; i < argc; ++i) args.push_back(argv[i]);
  args.push_back(nullptr);
  execv(target, args.data());
  perror("maprisma-mail: exec maprisma-mail-mcp");
  return 127;
}

int main(int argc, char** argv) {
  if (argc >= 2 && (strcmp(argv[1], "mcp") == 0 || strcmp(argv[1], "--mcp") == 0)) {
    return exec_mcp(argc, argv);
  }
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
