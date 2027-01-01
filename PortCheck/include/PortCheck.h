#include <stdbool.h>
#include <sys/types.h>
bool tern_ready_mode(pid_t pid, int port, int controller, bool sharing);
bool tern_ready(pid_t pid, int port, int controller);
bool tern_closing_only(int port);
bool tern_child(pid_t pid, pid_t parent);
