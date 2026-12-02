package plugin

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
)

// ToolDeliveryKey preserves component boundaries without retaining opaque
// provider identifiers in the public tool transcript.
func ToolDeliveryKey(parts ...string) string {
	wire, _ := json.Marshal(parts)
	sum := sha256.Sum256(wire)
	return hex.EncodeToString(sum[:])
}
