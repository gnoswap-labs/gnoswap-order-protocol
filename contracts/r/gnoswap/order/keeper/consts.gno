package keeper

import (
	"gno.land/p/gnoswap/order/access/manager/v0"
)

// Roles registered at deployment.
const (
	DCAKeeperRole   manager.RoleId = 1
	LimitKeeperRole manager.RoleId = 2
)

// Role labels registered at deployment.
const (
	DCAKeeperLabel   = "DCA_ORDER_KEEPER"
	LimitKeeperLabel = "LIMIT_ORDER_KEEPER"
)

// DCA order realm target and selectors.
const (
	DCATarget                             = "gno.land/r/gnoswap/order/dca"
	SelectorExecuteGroup manager.Selector = "ExecuteGroup"
)

// maxLabelLength bounds a role label.
const maxLabelLength = 64
