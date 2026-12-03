package profile

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
)

var ErrClientAdmissionBusy = errors.New("native profile startup or maintenance is in progress")
var ErrClientLeaseBusy = errors.New("a native client holds the profile lease")

const clientLeaseDirectory = "mokusei-profile-leases-v1"
const clientAdmissionFile = "admission.lock"

func clientLeaseName(dataDir string) string {
	digest := sha256.Sum256([]byte(dataDir))
	return hex.EncodeToString(digest[:]) + ".lock"
}
