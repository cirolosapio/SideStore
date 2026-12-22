// What a UDP socket returns after the kernel reclaims it, as iOS does with a suspended app
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
int pid_shutdown_sockets(int pid, int level);
int main(void) {
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(51899), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    if (bind(s, (void *)&a, sizeof a)) return perror("bind"), 1;
    printf("pid_shutdown_sockets = %d (%s)\n", pid_shutdown_sockets(getpid(), 2), strerror(errno));
    struct timeval t = {0, 5000};
    char b[8];
    errno = 0; int r = setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t); printf("setsockopt = %d (%d %s)\n", r, errno, strerror(errno));
    for (int i = 0; i < 3; i++) { errno = 0; long n = recv(s, b, 8, 0); printf("recv = %ld (%d %s)\n", n, errno, strerror(errno)); }
    printf("fd open = %d\n", fcntl(s, F_GETFD) != -1);
    int s2 = socket(AF_INET, SOCK_DGRAM, 0);
    errno = 0; r = bind(s2, (void *)&a, sizeof a); printf("second bind, old still open = %d (%s)\n", r, strerror(errno));
    close(s); int s3 = socket(AF_INET, SOCK_DGRAM, 0);
    errno = 0; r = bind(s3, (void *)&a, sizeof a); printf("bind after close = %d (%s)\n", r, strerror(errno));
}
