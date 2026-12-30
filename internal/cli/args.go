package cli

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"slices"
)

// SplitArgs separates the positional tail after the first bare "--".
func SplitArgs(args []string) (before, tail []string) {
	if i := slices.Index(args, "--"); i >= 0 {
		return args[:i:i], args[i+1:]
	}
	return args, nil
}

// ParseArgs parses flags that may appear anywhere among positional arguments. Everything after a
// bare "--" is positional. ok is false when the caller should return code (help or usage error).
func ParseArgs(env *Env, fs *flag.FlagSet, usage string) (pos []string, code int, ok bool) {
	fs.SetOutput(io.Discard)
	fs.Usage = func() {}
	args, tail := SplitArgs(env.Args)
	for {
		if err := fs.Parse(args); err != nil {
			if errors.Is(err, flag.ErrHelp) {
				_, _ = fmt.Fprint(env.Stdout, usage)
				return nil, ExitOK, false
			}
			return nil, Usagef(env, "%s: %v; run rice-agent %s --help", fs.Name(), err, fs.Name()), false
		}
		rest := fs.Args()
		if len(rest) == 0 {
			break
		}
		pos = append(pos, rest[0])
		args = rest[1:]
	}
	return append(pos, tail...), ExitOK, true
}
