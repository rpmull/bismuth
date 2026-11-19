// net on Linux and macOS: BSD sockets and poll.

@cname("socket") extern c fn c_socket(i32 domain, i32 kind, i32 proto) : i32;
@cname("bind") extern c fn c_bind(i32 fd, *u8 addr, u32 len) : i32;
@cname("listen") extern c fn c_listen(i32 fd, i32 backlog) : i32;
@cname("accept") extern c fn c_accept(i32 fd, *u8 addr, *u32 len) : i32;
@cname("connect") extern c fn c_connect(i32 fd, *u8 addr, u32 len) : i32;
@cname("send") extern c fn c_send(i32 fd, *u8 buf, int n, i32 flags) : int;
@cname("recv") extern c fn c_recv(i32 fd, *u8 buf, int n, i32 flags) : int;
@cname("sendto") extern c fn c_sendto(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, u32 len) : int;
@cname("recvfrom") extern c fn c_recvfrom(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, *u32 len) : int;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("setsockopt") extern c fn c_setsockopt(i32 fd, i32 level, i32 name, *u8 val, u32 len) : i32;
@cname("getaddrinfo") extern c fn c_getaddrinfo(*u8 host, *u8 port, *u8 hints, *u8 res) : i32;
@cname("freeaddrinfo") extern c fn c_freeaddrinfo(*u8 res);
@cname("poll") extern c fn c_poll(*u8 fds, u64 n, i32 timeout) : i32;
@cname("getsockname") extern c fn c_getsockname(i32 fd, *u8 addr, *u32 len) : i32;

// struct pollfd: i32 fd, i16 events, i16 revents
const POLLFD_SIZE = 8;

fn pollSet(*u8 fds, int i, i32 fd) -> unsafe {
    let p = mem.cast<i32>(mem.offset(fds, i * POLLFD_SIZE));
    p[0] = fd;
    p[1] = 1; // events POLLIN, revents 0
}

fn pollReady(*u8 fds, int i) : bool -> unsafe { mem.cast<i16>(mem.offset(fds, i * POLLFD_SIZE + 6))[0] != 0 };
