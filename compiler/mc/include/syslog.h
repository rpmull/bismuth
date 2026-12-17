#ifndef _MC_SYSLOG_H
#define _MC_SYSLOG_H
/* No system log: messages are dropped. */
#define LOG_EMERG 0
#define LOG_ALERT 1
#define LOG_CRIT 2
#define LOG_ERR 3
#define LOG_WARNING 4
#define LOG_NOTICE 5
#define LOG_INFO 6
#define LOG_DEBUG 7
#define LOG_PID 0x01
#define LOG_CONS 0x02
#define LOG_NDELAY 0x08
#define LOG_USER (1 << 3)
#define LOG_DAEMON (3 << 3)
static inline void openlog(const char *ident, int opt, int facility) { (void)ident; (void)opt; (void)facility; }
static inline void closelog(void) {}
static inline void syslog(int prio, const char *fmt, ...) { (void)prio; (void)fmt; }
#endif
