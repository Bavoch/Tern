#include "PortCheck.h"
#include <sys/sysctl.h>
#include <sys/socketvar.h>
#include <netinet/in.h>
#include <netinet/in_pcb.h>
#include <netinet/tcp_var.h>
#include <netinet/tcp_fsm.h>
#include <stdlib.h>

// SO_REUSEADDR alone may shadow a wildcard listener. Reject unknown layouts
// and allow only connections that have already begun active close.
bool tern_closing_only(int port) {
    const char *key = "net.inet.tcp.pcblist64";
    size_t size = 0;
    if (sysctlbyname(key, NULL, &size, NULL, 0) || !size || size > 32*1024*1024) return false;
    char *data = malloc(size);
    if (!data) return false;
    bool found = false, complete = false;
    if (!sysctlbyname(key, data, &size, NULL, 0) && size >= sizeof(struct xinpgen)) {
        struct xinpgen *header = (void *)data;
        size_t offset = header->xig_len;
        while (offset >= sizeof(*header) && offset <= size - sizeof(*header)) {
            struct xtcpcb64 *entry = (void *)(data + offset);
            if (entry->xt_len == sizeof(*header)) {
                complete = offset + sizeof(*header) == size;
                break;
            }
            if (entry->xt_len != sizeof(*entry) || entry->xt_len > size - offset) break;
            if (entry->xt_inpcb.inp_lport == htons(port)) {
                if (entry->t_state != TCPS_TIME_WAIT && entry->t_state != TCPS_FIN_WAIT_1 &&
                    entry->t_state != TCPS_FIN_WAIT_2 && entry->t_state != TCPS_CLOSING) break;
                found = true;
            }
            offset += entry->xt_len;
        }
    }
    free(data);
    return found && complete;
}
