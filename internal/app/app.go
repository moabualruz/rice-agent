package app

import (
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"

	"github.com/moabualruz/rice-agent/internal/cli"
)

type resultWriter struct {
	dst io.Writer
	err error
}

func (w *resultWriter) Write(p []byte) (int, error) {
	if w.err != nil {
		return 0, w.err
	}
	n, err := w.dst.Write(p)
	if n < len(p) && err == nil {
		err = io.ErrShortWrite
	}
	w.err = err
	return n, err
}

func Run(env *cli.Env) int {
	out := &resultWriter{dst: env.Stdout}
	cmd := *env
	cmd.Stdout = out
	code := dispatch(&cmd)
	if code == cli.ExitOK && out.err != nil {
		return cli.Envf(env, "stdout: %v", out.err)
	}
	return code
}

func dispatch(env *cli.Env) int {
	if len(env.Args) == 2 && env.Args[0] == "help" { // help find is find --help
		env.Args = []string{env.Args[1], "--help"}
	} else if len(env.Args) > 0 && env.Args[0] == "--version" {
		env.Args[0] = "version"
	}
	if len(env.Args) == 0 || env.Args[0] == "--help" || env.Args[0] == "-h" || env.Args[0] == "help" {
		usage(env)
		if len(env.Args) == 0 {
			return cli.ExitUsage
		}
		return cli.ExitOK
	}
	command, ok := cli.Lookup(env.Args[0])
	if !ok {
		return cli.Usagef(env, "unknown command %q; run rice-agent --help", env.Args[0])
	}
	env.Args = env.Args[1:]
	return command.Run(env)
}

func usage(env *cli.Env) {
	_, _ = fmt.Fprintln(env.Stdout, "Usage: rice-agent <command> [flags]")
	_, _ = fmt.Fprintln(env.Stdout, "Decide reuse before acting: find existing tools, build verified ones when work repeats.")
	_, _ = fmt.Fprintln(env.Stdout)
	for _, name := range cli.Names() {
		command, _ := cli.Lookup(name)
		_, _ = fmt.Fprintf(env.Stdout, "  %-12s %s\n", name, command.Summary)
	}
	_, _ = fmt.Fprintln(env.Stdout)
	_, _ = fmt.Fprintln(env.Stdout, "After --, all arguments are positional.")
	_, _ = fmt.Fprintln(env.Stdout, "A failed or short write to stdout changes exit 0 to 3. Other exit codes stay the same.")
	_, _ = fmt.Fprintln(env.Stdout, "Exit codes: 0 success, 1 negative result, 2 usage, 3 environment. Details: rice-agent guide")
}

func Main() {
	// Let stdout report a broken pipe without changing how child processes handle it.
	signal.Notify(make(chan os.Signal, 1), syscall.SIGPIPE)
	os.Exit(Run(cli.OSEnv(os.Args[1:])))
}
