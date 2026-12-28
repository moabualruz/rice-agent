package gates

import (
	"runtime"
	"sync"

	"github.com/moabualruz/rice-agent/internal/manifest"
)

// parallelTests is how many tools may run their own tests at once. They are separate programs in folders of their own
// and wait most of the time; the bound keeps those with short time limits honest.
func parallelTests() int { return min(4, runtime.NumCPU()) }

// ToolTestsPass runs the behavior test of each manifest under the same limits and environment as G5 and reports by name
// which ones passed.
func ToolTestsPass(tools []*manifest.Tool) map[string]bool {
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

func runToolTest(t *manifest.Tool) proc {
	return runProc(t.Dir, testTimeout, true, "bash", "-c", t.Test)
}
