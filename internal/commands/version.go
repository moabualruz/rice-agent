// Package commands registers every rice-agent subcommand. Each command lives in its own file and
// registers itself from init, so parallel work never edits a shared dispatch table.
package commands

import (
	"fmt"

	"github.com/moabualruz/rice-agent/internal/cli"
)

// Version is set at build time with -ldflags "-X github.com/moabualruz/rice-agent/internal/commands.Version=v0.1.0".
var Version = "dev"

func init() {
	cli.Register(cli.Command{Name: "version", Summary: "print the build version", Run: func(env *cli.Env) int {
		args, tail := cli.SplitArgs(env.Args)
		if len(args) > 0 {
			if args[0] == "--help" || args[0] == "-h" {
				fmt.Fprintln(env.Stdout, "Usage: rice-agent version\n\nPrints the build version.")
				return cli.ExitOK
			}
			return cli.Usagef(env, "version: unexpected argument %q", args[0])
		}
		if len(tail) > 0 {
			return cli.Usagef(env, "version: unexpected argument %q", tail[0])
		}
		fmt.Fprintln(env.Stdout, Version)
		return cli.ExitOK
	}})
}
