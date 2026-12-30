package model

import (
	"log"
	"time"

	"github.com/ostcar/sticky"
)

// Event is the same as sticky.Event
type Event = sticky.Event[Model]

// Model holds the data in memory.
type Model struct {
	current struct {
		start   time.Time
		comment Maybe[string]
		tags    []string
	}

	periods map[int]Period
}

// New returns an initialized Model.
func New() Model {
	return Model{periods: make(map[int]Period)}
}

// Period is a duration of time.
type Period struct {
	ID       int
	Start    time.Time
	Duration time.Duration
	Comment  Maybe[string]
	Billed   bool
	Tags     []string
}

// Start starts the timer.
func (m Model) Start(comment Maybe[string], tags []string) Event {
	log.Printf("start event")
	return eventStart{Comment: comment, Tags: tags}
}

// Stop stops the timer.
func (m Model) Stop(comment Maybe[string], tags Maybe[[]string]) (int, Event) {
	log.Printf("stop event")
	nextID := m.nextID()

	return nextID, eventStop{Comment: comment, ID: nextID, Tags: tags}
}

func (m Model) nextID() int {
	nextID := 1
	for id := range m.periods {
		if nextID <= id {
			nextID = id + 1
		}
	}
	return nextID
}

// Delete removes an existing period.
func (m Model) Delete(id int) Event {
	log.Printf("delete event for %d", id)
	return eventDelete{ID: id}
}

// Insert creates a new period.
func (m *Model) Insert(start time.Time, duration time.Duration, comment Maybe[string], tags []string) (int, Event) {
	log.Printf("insert event")
	nextID := m.nextID()
	return nextID, eventInsertV2{
		ID:       nextID,
		Start:    sticky.JSONTime(start),
		Duration: sticky.JSONDuration(duration),
		Comment:  comment,
		Tags:     tags,
	}
}

// Edit changes an existing period.
func (m *Model) Edit(
	id int,
	start Maybe[sticky.JSONTime],
	duration Maybe[sticky.JSONDuration],
	comment Maybe[string],
	billed Maybe[bool],
	tags Maybe[[]string],
) Event {
	log.Printf("edit event for id %d", id)
	return eventEditV2{
		ID:       id,
		Start:    start,
		Duration: duration,
		Comment:  comment,
		Billed:   billed,
		Tags:     tags,
	}
}

// List returns all periods.
func (m *Model) List() []Period {
	periods := make([]Period, 0, len(m.periods))
	for _, p := range m.periods {
		periods = append(periods, p)
	}
	return periods
}

// Billed set the billed status of many periods.
func (m *Model) Billed(ids []int, billed bool) Event {
	log.Printf("billed event for ids %v", ids)
	return eventBilled{IDs: ids, Billed: billed}
}

// Running tells if the timer is currently running.
//
// If its running, it returns the start time and the comment.
func (m *Model) Running() (start time.Time, comment Maybe[string], ok bool) {
	if m.current.start.IsZero() {
		return time.Time{}, Maybe[string]{}, false
	}

	return m.current.start, m.current.comment, true
}
