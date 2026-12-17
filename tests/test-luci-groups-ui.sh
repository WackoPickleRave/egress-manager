#!/bin/bash
TEST_LIB="${TEST_LIB:-./tests/lib/test-framework.sh}"
[ -f "$TEST_LIB" ] || TEST_LIB="/usr/lib/egress-manager/tests/lib/test-framework.sh"
. "$TEST_LIB"
suite_start "LuCI Groups UI"
PROJECT_DIR="${EGRESS_MANAGER_PROJECT_DIR:-.}"
UI="$PROJECT_DIR/openwrt-luci/applications/luci-app-egress-manager/htdocs/luci-static/resources/view/egress-manager/groups.js"
MENU="$PROJECT_DIR/openwrt-luci/applications/luci-app-egress-manager/root/usr/share/luci/menu.d/luci-app-egress-manager.json"
assert_file_exists "Groups view exists" "$UI"
if [ -f "$UI" ]; then
    assert_file_contains "Groups use staged form map" "$UI" "new form.Map('egress-manager'"
    assert_file_contains "Groups edit named Group sections" "$UI" "form.GridSection, 'group'"
    assert_file_contains "Group additions skip a separate technical name" "$UI" \
        'groups.anonymous = true;'
    assert_file_not_contains "Group additions do not request a technical name" "$UI" \
        'groups.anonymous = false;'
    assert_file_contains "Group defaults use the generated section id" "$UI" \
        'var generatedSectionId = this.map.addedSection;'
    assert_file_contains "Group additions allocate a stable named section" "$UI" \
        "allocateSectionId('group_')"
    assert_file_contains "Group technical ids avoid every existing section" "$UI" \
        "uci.sections('egress-manager').forEach"
    assert_file_contains "Groups edit membership sections" "$UI" "form.GridSection, 'group_member'"
    assert_file_contains "Group Member additions skip a separate technical name" "$UI" \
        'members.anonymous = true;'
    assert_file_not_contains "Group Member additions do not request a technical name" "$UI" \
        'members.anonymous = false;'
    assert_file_contains "Group Member additions allocate a stable named section" "$UI" \
        "allocateSectionId('member_')"
    assert_file_contains "Group Member additions pass the generated name to LuCI" "$UI" \
        'inheritedMemberAdd.call(this, ev, generatedSectionId)'
    assert_file_contains "membership references Group" "$UI" "form.ListValue, 'group'"
    assert_file_contains "membership references reusable Egress" "$UI" "form.ListValue, 'egress'"
    assert_file_contains "priority belongs to membership" "$UI" "'priority'"
    assert_file_contains "membership choices are replaced instead of appended" "$UI" \
        'resetChoices'
    assert_file_contains "Group Member table resolves human-readable labels" "$UI" \
        'choiceLabel'
    assert_file_contains "routing id is represented" "$UI" "'routing_id'"
    assert_file_contains "routing ids allocate lowest unused value" "$UI" 'allocateRoutingId'
    assert_file_contains "duplicate memberships use one shared validator" "$UI" \
        'validateMembership'
    assert_file_contains "duplicate memberships are rejected when Group changes" "$UI" \
        'groupOption.validate = function'
    assert_file_contains "duplicate memberships are rejected when Egress changes" "$UI" \
        'egressOption.validate = function'
    assert_file_contains "Groups show active Egress" "$UI" 'Active Egress'
    assert_file_contains "Groups show the active Egress human-readable name" "$UI" \
        "choiceLabel('egress', runtime[sectionId].egress)"
    assert_file_contains "Group Members show runtime status" "$UI" \
        "members.option(form.DummyValue, 'status', _('Status'))"
    assert_file_contains "active Group Members are identified from Group runtime" "$UI" \
        'runtime[groupId].egress === egressId'
    assert_file_contains "active Group Members show Active" "$UI" \
        "_('Active') : '-'"
    assert_file_contains "Groups show runtime status" "$UI" "'status'"
    assert_file_contains "Groups show runtime errors" "$UI" 'Error'
    assert_file_contains "Group runtime RPC keeps its full object" "$UI" \
        "expect: { '': { egresses: {}, groups: {}, state: {}, read_error: null } }"
    assert_file_contains "default Group deletion is guarded" "$UI" \
        'Choose another default Group in Settings before deleting this Group.'
    assert_file_contains "referenced Group deletion is guarded" "$UI" \
        'Remove this Group from all Lists and delete its memberships first.'
fi
assert_file_contains "Groups menu route exists" "$MENU" \
    'admin/services/egress-manager/groups'
[ "$TESTS_FAILED" -eq 0 ]
