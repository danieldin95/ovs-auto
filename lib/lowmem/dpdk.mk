# Only the DPDK AT target uses the small VM settings.
check-dpdk: AUTOTEST_PATH := $(dir $(lastword $(MAKEFILE_LIST))):$(AUTOTEST_PATH)
check-dpdk: export OVS_TEST_VSCTL := $(CURDIR)/utilities/ovs-vsctl
