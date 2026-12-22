#!/bin/sh
#
# Epilog of the queue dbwriter_long_usage.q of the long-running dbwriter test.
# Appends two custom usage values to the usage file of the shepherd. The execd
# adds them to the accounting record, and the dbwriter stores them in
# sge_job_usage_values. Phase G asserts that the deletion rule of the scope
# "job" deletes these rows together with the job.
#
# SGE_JOB_SPOOL_DIR is the spool directory of the job, set by the shepherd.
#

echo "custom_dbwl_count=42" >> "$SGE_JOB_SPOOL_DIR/usage"
echo "custom_dbwl_value=7.5" >> "$SGE_JOB_SPOOL_DIR/usage"
exit 0
