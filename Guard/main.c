#include <signal.h>
#include <errno.h>
#include <unistd.h>
#include <sys/wait.h>
#include <sys/event.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>

// Only used by the unprivileged client. EOF on its private pipe also covers SIGKILL.
int main(int argc, char **argv) {
    if (argc != 6 || geteuid()==0) return 1;
    int queue = kqueue();
    if (queue < 0) return 1;
    fcntl(queue,F_SETFD,FD_CLOEXEC);
    signal(SIGTERM,SIG_IGN); signal(SIGINT,SIG_IGN); signal(SIGPIPE,SIG_IGN);
    pid_t pid = fork();
    if (pid < 0) return 1;
    if (!pid) {
        signal(SIGTERM,SIG_DFL); signal(SIGINT,SIG_DFL);
        int null = open("/dev/null",O_RDWR);
        if (null < 0 || dup2(null,0)<0 || dup2(null,1)<0) _exit(1);
        close(null); execv(argv[1],argv+1); _exit(1);
    }
    struct kevent changes[2],event;
    EV_SET(&changes[0],0,EVFILT_READ,EV_ADD,0,0,NULL);
    EV_SET(&changes[1],pid,EVFILT_PROC,EV_ADD,NOTE_EXIT,0,NULL);
    if (!kevent(queue,changes,2,NULL,0,NULL) && write(1,&pid,sizeof pid)==sizeof pid) {
        while (kevent(queue,NULL,0,&event,1,NULL)<0 && errno==EINTR) {}
    }
    // The child remains unreaped until here; its PID cannot be reused.
    kill(pid,SIGTERM);
    for(int i=0;i<30;i++) {
        if (waitpid(pid,NULL,WNOHANG)==pid) return 0;
        usleep(100000);
    }
    kill(pid,SIGKILL); waitpid(pid,NULL,0); return 0;
}
