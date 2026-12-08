#!/bin/bash
# =============================================================================
# exadata_cell_health.sh
# Quick health and tuning check of all Exadata storage cells with dcli:
# flash cache mode and hit ratios, Smart Flash Log, IORM plan, open alerts,
# offline or failed disks, and cell CPU.
#
# Run as : celladmin (or root) on a database node, with dcli SSH equivalence
# Needs  : a cell_group file listing the cells (default ~/cell_group)
# Versions: Exadata System Software 19.x, 20.x, 21.x, 22.x, 23.x, 24.x, 25.x
# Changes nothing. Read-only (LIST commands only).
#
# Bajwa Consulting Services - https://bajwaconsulting.com/scripts/
# =============================================================================
CG=${1:-$HOME/cell_group}
[ -f "$CG" ] || { echo "Cell group file $CG not found. Usage: $0 [cell_group_file]"; exit 1; }
D="dcli -g $CG -l ${CELLUSER:-celladmin}"

hdr() { echo; echo "=== $1 ==="; }

hdr "Cell software version and status"
$D "cellcli -e list cell attributes name,releaseVersion,status,flashCacheMode"

hdr "Flash cache size and status"
$D "cellcli -e list flashcache attributes name,size,status"

hdr "Flash cache read hit ratio (FC_IO_RQ_R = served from flash, FC_IO_RQ_R_MISS = misses)"
$D "cellcli -e list metriccurrent where name like \'FC_IO_RQ_R.*\' attributes name,metricValue"

hdr "Smart Flash Log (redo writes served by flash)"
$D "cellcli -e list flashlog attributes name,size,status"

hdr "IORM plan (objective and database plan)"
$D "cellcli -e list iormplan detail" | grep -E "objective|dbplan|name|status"

hdr "Disks not normal (should print nothing)"
$D "cellcli -e list physicaldisk where status != normal attributes name,diskType,status"
$D "cellcli -e list griddisk where asmModeStatus != ONLINE attributes name,asmModeStatus,asmDeactivationOutcome"

hdr "Open alerts (not yet examined)"
$D "cellcli -e list alerthistory where examinedBy = \'\' and severity != info attributes beginTime,severity,alertMessage" | tail -40

hdr "Cell CPU % (current)"
$D "cellcli -e list metriccurrent CL_CPUT attributes name,metricValue"

echo
echo "Next: compare cells. One cell with lower flash hits, higher CPU or a"
echo "disk problem slows every Smart Scan that touches it."
