#include "PortCheck.h"
#include <libproc.h>
#include <arpa/inet.h>
#include <stdlib.h>
#include <unistd.h>

bool tern_child(pid_t pid, pid_t parent) {
    struct proc_bsdinfo info;
    if (pid <= 1 || parent <= 1) return false;
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) == sizeof info
        && info.pbi_ppid == (uint32_t)parent;
}
static bool owns(pid_t pid, int port, int controller, bool sharing) {
    int size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (size <= 0 || size > 16*1024*1024) return false;
    size += 32*sizeof(struct proc_fdinfo);
    struct proc_fdinfo *fds = malloc(size);
    if (!fds) return false;
    int n = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, size);
    int found = controller ? 0 : 4;
    for (int i=0; i<n/(int)sizeof(*fds) && found!=7; i++) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo info;
        if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &info, sizeof info) != sizeof info) continue;
        struct socket_info *s = &info.psi;
        if (s->soi_family != AF_INET && s->soi_family != AF_INET6) continue;
        bool tcp = s->soi_kind == SOCKINFO_TCP && s->soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN;
        if (!tcp && s->soi_protocol != IPPROTO_UDP) continue;
        struct in_sockinfo *in = tcp ? &s->soi_proto.pri_tcp.tcpsi_ini : &s->soi_proto.pri_in;
        bool local = s->soi_family == AF_INET && in->insi_laddr.ina_46.i46a_addr4.s_addr == htonl(INADDR_LOOPBACK);
        bool wildcard = s->soi_family == AF_INET ? in->insi_laddr.ina_46.i46a_addr4.s_addr == 0
            : IN6_IS_ADDR_UNSPECIFIED(&in->insi_laddr.ina_6);
        if (ntohs(in->insi_lport) == port && (sharing ? wildcard : local)) found |= tcp ? 1 : 2;
        if (tcp && local && ntohs(in->insi_lport) == controller) found |= 4;
    }
    free(fds);
    return found == 7;
}
bool tern_ready(pid_t pid, int port, int controller) {
    // The bridge follows the same core across live LAN changes. Both modes
    // require matching TCP and UDP ownership and a SOCKS handshake on loopback.
    return tern_ready_mode(pid, port, controller, false) ||
           tern_ready_mode(pid, port, controller, true);
}
bool tern_ready_mode(pid_t pid, int port, int controller, bool sharing) {
    if ((port != 7890 && (port < 17891 || port > 17922)) || !owns(pid,port,controller,sharing)) return false;
    int fd = socket(AF_INET,SOCK_STREAM,0);
    if (fd < 0) return false;
    int one = 1;
    struct timeval timeout = {1,0};
    setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof one);
    setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof timeout);
    setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof timeout);
    struct sockaddr_in addr = { .sin_len=sizeof addr,.sin_family=AF_INET,.sin_port=htons(port),.sin_addr.s_addr=htonl(INADDR_LOOPBACK) };
    unsigned char response[2];
    bool ok = !connect(fd,(struct sockaddr *)&addr,sizeof addr) && send(fd,"\x05\x01\x00",3,0)==3 && recv(fd,response,2,MSG_WAITALL)==2 && response[0]==5 && response[1]==0;
    close(fd);
    return ok && owns(pid,port,controller,sharing);
}
