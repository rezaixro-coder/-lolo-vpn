package proxy

import (
	"context"
	"time"

	"github.com/rezaixro-coder/-lolo-vpn/core/internal/guardian"
)

// SharedAccountName is the account the status names while the passes come
// from the LOLO VPN panel's shared account (ControllerConfig.PassSource).
const SharedAccountName = "LOLO shared"

// PassSource gives a proxy pass that something other than this program's
// own accounts obtained: the LOLO VPN panel mints them from the owner's
// linked Firefox Account. An error ends the attempt like a Guardian
// failure; one wrapping guardian.ErrQuotaExceeded is a spent quota.
type PassSource func(ctx context.Context) (*guardian.ProxyPassInfo, error)

// PassRefusedError is the panel's refusal of a pass: Reason is its code
// (not_linked, code_required, device_blocked, device_cap_daily, ...) and
// Message its words. Retrying before RetryAfter (or, without one, a long
// while) cannot help.
type PassRefusedError struct {
	Reason     string
	Message    string
	RetryAfter time.Duration
}

func (e *PassRefusedError) Error() string {
	if e.Message != "" {
		return "LOLO VPN panel: " + e.Message
	}
	return "LOLO VPN panel refused a pass: " + e.Reason
}

// NewQuotaError is the error for a spent quota that usage (may be nil)
// describes, as a PassSource returns it: errors.Is guardian.ErrQuotaExceeded,
// and the renewal waits for the reset.
func NewQuotaError(usage *guardian.ProxyUsage) error { return &passQuotaError{usage: usage} }

// WakePassFrom is WakePass, or, with source set (the shared account), the
// pass source gives it; a pass whose quota is spent is a quota error.
func (p *AccountPool) WakePassFrom(ctx context.Context, endpoint string, source PassSource) (*runtimeAuth, *guardian.ProxyPassInfo, error) {
	if source == nil {
		return p.WakePass(ctx, endpoint)
	}
	pass, err := source(ctx)
	if err != nil {
		return nil, nil, err
	}
	if isQuotaExhausted(pass) {
		return nil, nil, &passQuotaError{usage: pass.Usage}
	}
	return nil, pass, nil
}
