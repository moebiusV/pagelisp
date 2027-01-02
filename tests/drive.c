/* drive - type a file into a machine's console and record what it prints.
 * Copyright (c) 2026 David Walther.  ISC licence, see COPYING.
 *
 * drive [-w MARKER] [-k | -a END] INPUT COMMAND [ARG...]
 *
 * Runs COMMAND with its console on pipes.  Waits for MARKER in its output (the
 * end of the boot messages), then types INPUT one byte at a time, newline sent
 * as carriage return, waiting for each byte's echo before sending the next
 * (for a carriage return the line feed that follows it: a terminal layer may
 * send nothing for a return made at the left margin).
 * Everything printed after MARKER goes to standard output, without terminal
 * escape sequences, carriage returns and leading blank lines (the boot
 * firmware's, or the interpreter's first prompt).
 *
 * With -k the input is keys for a line editor: sent as they are, without
 * waiting for an echo.
 *
 * With -a the input is sent as fast as it is taken, as with -k, and the run
 * ends when END has been printed: one pause at the start, one at the end.  */
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

enum { TIMEOUT_MS = 20000, SETTLE_MS = 5, QUIET_MS = 500 };

struct buf {
	char *s;
	size_t len, cap;
};

static pid_t child;

static void die(const char *why)
{
	fprintf(stderr, "drive: %s\n", why);
	if (child > 0)
		kill(child, SIGTERM);
	exit(1);
}

static void put(struct buf *b, char c)
{
	if (b->len == b->cap) {
		size_t cap = b->cap ? b->cap * 2 : 4096;
		char *s = cap > b->cap ? realloc(b->s, cap) : NULL;
		if (!s)
			die("out of memory");
		b->s = s;
		b->cap = cap;
	}
	b->s[b->len++] = c;
}

/* Append what arrives within ms milliseconds.  0 if nothing did. */
static int receive(int fd, struct buf *b, int ms)
{
	struct pollfd p = { .fd = fd, .events = POLLIN };
	char chunk[4096];
	if (poll(&p, 1, ms) <= 0)
		return 0;
	ssize_t n = read(fd, chunk, sizeof chunk);
	if (n <= 0)
		return 0;
	for (ssize_t i = 0; i < n; i++)
		put(b, chunk[i]);
	return 1;
}

/* Offset just past the first occurrence of s at or after from, else 0. */
static size_t find(const struct buf *b, size_t from, const char *s, size_t n)
{
	for (size_t i = from; i + n <= b->len; i++)
		if (!memcmp(b->s + i, s, n))
			return i + n;
	return 0;
}

static size_t expect(int fd, struct buf *b, size_t from, const char *s, size_t n)
{
	size_t at;
	while (!(at = find(b, from, s, n)))
		if (!receive(fd, b, TIMEOUT_MS))
			die("timed out waiting for the machine");
	return at;
}

/* Print one line, without the line editor's prompt. */
static void print_line(const char *line, size_t n)
{
	if (n >= 2 && !memcmp(line, "> ", 2)) {
		line += 2;
		n -= 2;
	}
	fwrite(line, 1, n, stdout);
}

/* Print what was received without escape sequences and carriage returns.  A
 * line erased (ESC [ K, as a line editor redraws one) is forgotten. */
static void print_clean(const struct buf *b, size_t i)
{
	size_t n = 0;
	char *line = malloc(b->len + 1);
	if (!line)
		die("out of memory");
	while (i < b->len && (b->s[i] == '\r' || b->s[i] == '\n'))
		i++;
	while (i < b->len) {
		unsigned char c = b->s[i++];
		if (c == 033 && i < b->len) {
			if (b->s[i++] == '[') {
				while (i < b->len && (b->s[i] < '@' || b->s[i] > '~'))
					i++;
				if (i < b->len && b->s[i] == 'K')
					n = 0;
			} else
				continue;
			i++;
		} else if (c != '\r' && c != '\0') {
			line[n++] = (char)c;
			if (c == '\n') {
				print_line(line, n);
				n = 0;
			}
		}
	}
	print_line(line, n);
	free(line);
}

int main(int argc, char **argv)
{
	const char *marker = NULL, *end = NULL;
	int keys = 0, arg = 1, in[2], out[2], c;
	struct buf b = { 0 };
	size_t start = 0, seen;

	if (argc > arg + 1 && !strcmp(argv[arg], "-w")) {
		marker = argv[arg + 1];
		arg += 2;
	}
	if (argc > arg && !strcmp(argv[arg], "-k")) {
		keys = 1;
		arg++;
	} else if (argc > arg + 1 && !strcmp(argv[arg], "-a")) {
		end = argv[arg + 1];
		keys = 1;
		arg += 2;
	}
	if (argc < arg + 2)
		die("usage: drive [-w MARKER] [-k] INPUT COMMAND [ARG...]");
	FILE *input = fopen(argv[arg], "rb");
	if (!input)
		die("cannot open the input file");
	if (pipe(in) || pipe(out))
		die("pipe failed");
	child = fork();
	if (child < 0)
		die("fork failed");
	if (!child) {
		dup2(in[0], 0);
		dup2(out[1], 1);
		close(in[0]);
		close(in[1]);
		close(out[0]);
		close(out[1]);
		execvp(argv[arg + 1], argv + arg + 1);
		perror(argv[arg + 1]);
		_exit(127);
	}
	close(in[0]);
	close(out[1]);
	signal(SIGPIPE, SIG_IGN);

	if (marker)
		start = expect(out[0], &b, 0, marker, strlen(marker));
	while (receive(out[0], &b, QUIET_MS))
		;
	seen = b.len;
	while ((c = getc(input)) != EOF) {
		char key = c == '\n' && !keys ? '\r' : (char)c;
		if (write(in[1], &key, 1) != 1)
			die("the machine stopped reading");
		/* An editing key need not show: only wait for quiet. */
		if (!keys)
			seen = expect(out[0], &b, seen,
				      key == '\r' ? "\n" : &key, 1);
		/* -a takes what has come, and does not wait for more */
		while (receive(out[0], &b, end ? 0 : SETTLE_MS))
			;
	}
	if (end)
		expect(out[0], &b, seen, end, strlen(end));
	/* The reply to the last line ends in a newline: wait for it, however
	 * long the machine computes in silence, then for quiet. */
	if (!keys)
		expect(out[0], &b, seen, "\n", 1);
	while (receive(out[0], &b, QUIET_MS))
		;
	fclose(input);
	kill(child, SIGTERM);
	waitpid(child, NULL, 0);
	print_clean(&b, start);
	return ferror(stdout) || fflush(stdout) ? 1 : 0;
}
