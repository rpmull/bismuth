// UDP over loopback, as a userspace WireGuard device's sockets carry it:
// one thread sends 200000 datagrams of 1400 bytes to another, which
// receives them. The receiver acknowledges every 16th datagram and the
// sender keeps at most 64 unacknowledged, so the socket buffer never
// overflows and nothing is lost (a missed acknowledgement times out and
// the sender goes on). Prints the count received; with an argument, also
// the rate. Plain blocking sockets.
#include <arpa/inet.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

enum { PACKETS = 200000, SIZE = 1400, ACK_EVERY = 16, WINDOW = 64 };

static int udp_bind(struct sockaddr_in *a) {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    memset(a, 0, sizeof *a);
    a->sin_family = AF_INET;
    a->sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    bind(fd, (struct sockaddr *)a, sizeof *a);
    socklen_t l = sizeof *a;
    getsockname(fd, (struct sockaddr *)a, &l);
    return fd;
}

static void set_timeout(int fd, long ms) {
    struct timeval tv = {ms / 1000, (ms % 1000) * 1000};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
}

static int rx_fd;
static long received;

static void *receiver(void *arg) {
    (void)arg;
    static unsigned char buf[65536];
    unsigned char ack = 1;
    set_timeout(rx_fd, 1000);
    while (received < PACKETS) {
        struct sockaddr_in from;
        socklen_t fl = sizeof from;
        ssize_t n = recvfrom(rx_fd, buf, sizeof buf, 0, (struct sockaddr *)&from, &fl);
        if (n < 0) break;
        if (n == SIZE) {
            received++;
            if (received % ACK_EVERY == 0) sendto(rx_fd, &ack, 1, 0, (struct sockaddr *)&from, fl);
        }
    }
    return NULL;
}

int main(int argc, char **argv) {
    struct sockaddr_in ra, ta;
    rx_fd = udp_bind(&ra);
    int tx = udp_bind(&ta);
    set_timeout(tx, 200);
    unsigned char pkt[SIZE], ack[16];
    for (int i = 0; i < SIZE; i++) pkt[i] = (unsigned char)i;
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    pthread_t th;
    pthread_create(&th, NULL, receiver, NULL);
    long sent = 0, acked = 0;
    while (sent < PACKETS) {
        while (sent - acked * ACK_EVERY >= WINDOW) {
            if (recv(tx, ack, sizeof ack, 0) >= 0) acked++; else acked = sent / ACK_EVERY;
        }
        pkt[0] = (unsigned char)sent;
        sendto(tx, pkt, SIZE, 0, (struct sockaddr *)&ra, sizeof ra);
        sent++;
    }
    pthread_join(th, NULL);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double dt = (double)(t1.tv_sec - t0.tv_sec) + (double)(t1.tv_nsec - t0.tv_nsec) / 1e9;
    printf("received %ld of %d\n", received, PACKETS);
    if (argc > 1) printf("%g packets/s, %g Gbit/s\n", received / dt, received * (double)SIZE * 8 / dt / 1e9);
    close(tx);
    close(rx_fd);
    return 0;
}
