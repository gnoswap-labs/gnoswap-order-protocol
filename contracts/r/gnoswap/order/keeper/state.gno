package keeper

import (
	"gno.land/p/gnoswap/order/access/manager/v0"
)

var (
	accessState manager.State

	// roleLabels holds every registered role and its label.
	roleLabels map[manager.RoleId]string
)

func init() {
	resetState()
}

// resetState registers the deployment roles and wires the order realm
// selectors. DCA rounds stay permissionless until admin or governance
// assigns ExecuteGroup to DCAKeeperRole. Limit fills require LimitKeeperRole.
func resetState() {
	accessState = manager.NewState()
	roleLabels = make(map[manager.RoleId]string)

	registerRole(DCAKeeperRole, DCAKeeperLabel)
	registerRole(LimitKeeperRole, LimitKeeperLabel)

	accessState.SetTargetFunctionRole(DCATarget, SelectorExecuteGroup, manager.PublicRole)
	emitTargetFunctionRoleUpdated(DCATarget, SelectorExecuteGroup, manager.PublicRole)
	accessState.SetTargetFunctionRole(LimitTarget, SelectorExecuteOrder, LimitKeeperRole)
	emitTargetFunctionRoleUpdated(LimitTarget, SelectorExecuteOrder, LimitKeeperRole)
}

func registerRole(role manager.RoleId, label string) {
	roleLabels[role] = label
	emitRoleLabel(role, label)
}

// nextCustomRoleId returns the id after the highest registered role,
// assigned by AddRole.
func nextCustomRoleId() manager.RoleId {
	next := manager.RoleId(1)
	for role := range roleLabels {
		if role >= next {
			next = role + 1
		}
	}

	return next
}

func isRegisteredRole(role manager.RoleId) bool {
	_, found := roleLabels[role]
	return found
}

func isLabelTaken(label string) bool {
	for _, existing := range roleLabels {
		if existing == label {
			return true
		}
	}

	return false
}
