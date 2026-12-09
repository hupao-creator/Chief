package codex

import "strings"

// Prompt Completion and Thread Read consume a deliverable. The public timeline
// also shows narration, including unphased messages preceding tool calls.
type completionText struct {
	messages    map[string]*completionMessage
	order       []string
	legacyStart int
}

type completionMessage struct {
	text       strings.Builder
	phase      string
	question   bool
	beforeTool bool
	inSnapshot bool
}

func (a *completionText) message(id string) *completionMessage {
	if a.messages == nil {
		a.messages = make(map[string]*completionMessage)
	}
	m := a.messages[id]
	if m == nil {
		m = &completionMessage{}
		a.messages[id] = m
		a.order = append(a.order, id)
	}
	return m
}

func (a *completionText) item(i Map) string {
	id := str(i["id"])
	if id != "" && i["type"] == "agentMessage" {
		m := a.message(id)
		if phase := str(i["phase"]); phase != "" {
			m.phase = phase
		}
		if text, ok := i["text"].(string); ok {
			m.text.Reset()
			m.text.WriteString(text)
		}
		m.question = m.question || i["questions"] != nil
		return id
	}
	return ""
}

func (a *completionText) observe(method string, p Map) {
	switch method {
	case "item/agentMessage/delta":
		if id := str(p["itemId"]); id != "" {
			a.message(id).text.WriteString(str(p["delta"]))
		}
	case "item/started", "item/completed":
		i := obj(p["item"])
		if a.item(i) == "" && ParseActivity(i) != nil {
			for _, id := range a.order[a.legacyStart:] {
				a.messages[id].beforeTool = true
			}
			a.legacyStart = len(a.order)
		}
	case "turn/completed":
		// The terminal snapshot may be a suffix. Reconcile text and phase
		// without reviving an earlier pre-tool message as a legacy answer.
		items := arr(obj(p["turn"])["items"])
		lastTool := -1
		for index, value := range items {
			if ParseActivity(obj(value)) != nil {
				lastTool = index
			}
		}
		var suffix []string
		for index, value := range items {
			if id := a.item(obj(value)); id != "" {
				m := a.messages[id]
				m.beforeTool = m.beforeTool || index < lastTool
				if !m.inSnapshot {
					m.inSnapshot = true
					suffix = append(suffix, id)
				}
			}
		}
		if len(suffix) > 0 {
			prefix := a.order[:0]
			for _, id := range a.order {
				if !a.messages[id].inSnapshot {
					prefix = append(prefix, id)
				}
			}
			a.order = append(prefix, suffix...)
		}
	}
}

func (a *completionText) result() string {
	var final, legacy []string
	for _, id := range a.order {
		m := a.messages[id]
		if m.question {
			continue
		}
		switch m.phase {
		case "final_answer", "final":
			final = append(final, m.text.String())
		case "":
			if !m.beforeTool {
				legacy = append(legacy, m.text.String())
			}
		}
	}
	if len(final) > 0 {
		return strings.TrimSpace(strings.Join(final, "\n\n"))
	}
	return strings.TrimSpace(strings.Join(legacy, "\n\n"))
}
