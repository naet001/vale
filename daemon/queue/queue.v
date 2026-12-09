// Module queue is the worker pool. Workers poll the store for queued runs
// and execute them through the agent; the store's claim is atomic, so any
// number of workers can poll safely. Concurrency is bounded by the worker
// count (default 2). One conversation should normally have one active run;
// enqueue order is FIFO by creation time.
module queue

import daemon.agent
import daemon.store
import time

@[heap]
pub struct Queue {
mut:
	store   &store.Store
	agent   &agent.Agent
	workers int
	stop    bool
}

// new_queue creates the pool. workers <= 0 means 2.
pub fn new_queue(st &store.Store, ag &agent.Agent, workers int) &Queue {
	n := if workers > 0 { workers } else { 2 }
	return &Queue{
		store:   st
		agent:   ag
		workers: n
	}
}

pub fn (mut q Queue) start() {
	for _ in 0 .. q.workers {
		spawn q.worker_loop()
	}
}

pub fn (mut q Queue) stop() {
	q.stop = true
}

fn (mut q Queue) worker_loop() {
	for !q.stop {
		run := q.store.claim_next_run() or {
			time.sleep(150 * time.millisecond)
			continue
		}
		q.agent.run(run)
	}
}
