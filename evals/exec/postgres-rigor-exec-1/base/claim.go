// Package claim builds the fact_work_items lease-claim query.
package claim

// ClaimQuery returns the SQL workers use to claim pending work. The claim
// must skip rows locked by other workers instead of waiting on them.
func ClaimQuery() string {
	return "SELECT id FROM fact_work_items WHERE status = 'pending' " +
		"ORDER BY id LIMIT 100 FOR UPDATE"
}
