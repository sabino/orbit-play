#include <arpa/inet.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static int full(int fd, char *buf, int size, int sending) {
    int at = 0;
    while (at < size) {
        int n = sending ? write(fd, buf + at, size - at) : read(fd, buf + at, size - at);
        if (n <= 0) return 0;
        at += n;
    }
    return 1;
}

static struct sockaddr_in local(unsigned short port) {
    struct sockaddr_in addr = {0};
    addr.sin_len = sizeof(addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons(port);
    return addr;
}

int main(void) {
    int udp = socket(AF_INET, SOCK_DGRAM, 0), tcp = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in addr = local(18011), bridge = local(18012), player = {0};
    if (bind(udp, (struct sockaddr*)&addr, sizeof(addr)) ||
        connect(tcp, (struct sockaddr*)&bridge, sizeof(bridge))) { perror("Cast bridge"); return 1; }
    struct pollfd fds[2] = {{udp, POLLIN, 0}, {tcp, POLLIN, 0}};
    char bytes[1600];
    while (poll(fds, 2, -1) > 0) {
        if (fds[1].revents & (POLLERR | POLLHUP)) break;
        if (fds[0].revents & POLLIN) {
            socklen_t len = sizeof(player);
            int count = recvfrom(udp, bytes, sizeof(bytes), 0, (struct sockaddr*)&player, &len);
            if (count <= 0) continue;
            unsigned short size = htons(count);
            if (!full(tcp, (char*)&size, sizeof(size), 1) || !full(tcp, bytes, count, 1)) break;
        }
        if (fds[1].revents & POLLIN) {
            unsigned short size = 0;
            if (!full(tcp, (char*)&size, sizeof(size), 0)) break;
            int count = ntohs(size);
            if (count <= 0 || count > sizeof(bytes) || !full(tcp, bytes, count, 0)) break;
            if (player.sin_port) sendto(udp, bytes, count, 0, (struct sockaddr*)&player, sizeof(player));
        }
    }
    close(tcp);
    close(udp);
}
