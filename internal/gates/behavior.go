package gates

import (
	"os"
	"os/signal"
	"runtime"
	"sync"
	"syscall"

	"github.com/moabualruz/rice-agent/internal/manifest"
)

// parallelTests is how many tools may run their own tests at once. They are separate programs in folders of their own
// and wait most of the time; the bound keeps those with short time limits honest.
func parallelTests() int { return min(4, runtime.NumCPU()) }

// ToolTestsPass runs the behavior test of each manifest under the same limits and environment as G5 and reports by name
// which ones passed.
func ToolTestsPass(tools []*manifest.Tool) map[string]bool {
	defer hearSignals()()
	passed := make(map[string]bool, len(tools))
	var mu sync.Mutex
	var wg sync.WaitGroup
	slots := make(chan struct{}, parallelTests())
	for _, t := range tools {
		wg.Go(func() {
			slots <- struct{}{}
			defer func() { <-slots }()
			r := runToolTest(t)
			mu.Lock()
			defer mu.Unlock()
			passed[t.Name] = r.startErr == nil && !r.timedOut && r.code == 0
		})
	}
	wg.Wait()
	return passed
}

// hearSignals lets the programs started from now on receive SIGINT and SIGQUIT again. A shell starts a background command
// with both ignored, every child inherits that, and the test of a tool that cleans up on a signal then fails.
func hearSignals() (restore func()) {
	var ignored []os.Signal
	for _, s := range []os.Signal{syscall.SIGINT, syscall.SIGQUIT} {
		if signal.Ignored(s) {
			ignored = append(ignored, s)
		}
	}
	if len(ignored) == 0 {
		return func() {}
	}
	// A handled signal, unlike an ignored one, is back at its default in a new program.
	c := make(chan os.Signal, 1)
	signal.Notify(c, ignored...)
	return func() { signal.Ignore(ignored...) }
}

func runToolTest(t *manifest.Tool) proc {
	return runProc(t.Dir, testTimeout, true, "bash", "-c", t.Test)
}
