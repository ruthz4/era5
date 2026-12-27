#!/bin/bash
# -e: stop at the first failing command; pipefail: a failure inside a pipe also stops it.
# (The template's -f is left out: it turns off filename globbing.)
set -eo pipefail

# E3SM Coupled Model Group run_e3sm script template, adapted for:
#   ELM I-case forced by ERA5 6 hourly data on the ERA5r025 grid, with humidity, temperature,
#   wind speed, and pressure taken from ERA5 model level 136 (~30 m, "L136") instead of the
#   default 2 m / 10 m / surface fields. Summer 2003 (June to August).
# Configuration follows sprice's case 20260930.ERA5r025_r05_IcoswISC30E3r5.pm-cpu.20TR
# (same compset, grid, code, spin-up state, and user_nl files), so results can be compared.
#
# Run on a Perlmutter login node WITHOUT E3SM-Unified, after "module load python".
# Default run is a 5 day test (run='M_1x5_ndays'); set run='production' for June to August.
# FORCING='l136' reads the L136 fields; FORCING='default' runs the same case with the default
# 2 m / 10 m / surface fields. The forcing is part of the case name, so the two never share a case.
#
# Bash coding style inspired by:
# http://kfirlavi.herokuapp.com/blog/2012/11/14/defensive-bash-programming

main() {

# For debugging, uncomment line below
#set -x

# --- Configuration flags ----

# Machine and project
readonly MACHINE=pm-cpu
readonly PROJECT="e3sm"
readonly job_queue="regular"
readonly QUEUE="${job_queue}"     # passed to create_newcase --queue and set as JOB_QUEUE

# Simulation
readonly COMPSET="2000_DATM%ERA56HR_ELM%CNPRDCTCBCTOP_SICE_SOCN_MOSART_SGLC_SWAV_SIAC_SESP"
readonly RESOLUTION="ERA5r025_r05_IcoswISC30E3r5"
readonly FORCING="l136"         # 'l136' (model level 136, ~30 m) or 'default' (2 m / 10 m / surface)
readonly CASE_NAME="era5_${FORCING}_r025_2003"
# If this is part of a simulation campaign, ask your group lead about using a case_group label
# otherwise, comment out
#readonly CASE_GROUP="v3.LR"

# Code and compilation
# sprice's E3SM checkout (branch with deep firn and cold start changes); not fetched here
readonly CHECKOUT="20260623fork-deepfirnColdstart"
readonly BRANCH=""
readonly CHERRY=( )
readonly DEBUG_COMPILE=false

# Run options
# Only hybrid is supported and tested here: the run starts on START_DATE from the reference case
# state (RUN_REFCASE at RUN_REFDATE), and finidat points at that state. Other start types would need
# their own initial file and restart handling.
readonly MODEL_START_TYPE="hybrid"
readonly START_DATE="2003-06-01"

# Additional options for 'branch' and 'hybrid': sprice's spin-up state
readonly GET_REFCASE=TRUE
readonly RUN_REFDIR="/pscratch/sd/s/sprice/e3sm_scratch/pm-cpu/ERA5.20TR.staging.deepSnow"
readonly RUN_REFCASE="v3.LR.I.era5_1980s_hex_cld_srt_frn_spn"
readonly RUN_REFDATE="2128-01-02"
readonly ELM_INIT_FILE="${RUN_REFDIR}/${RUN_REFCASE}.elm.r.${RUN_REFDATE}-00000.nc"

# Reference case whose user_nl files are copied (sprice's ERA5r025 20TR run)
readonly REF_CASE_SCRIPTS="/pscratch/sd/s/sprice/e3sm_scratch/pm-cpu/20260930.ERA5r025_r05_IcoswISC30E3r5.pm-cpu.20TR/case"

# Settings for I-case forced by ERA5 data (2003 only; 2004 file list is not needed for June to August)
readonly DATM_MODE="ERA56HR"
readonly DATM_HIST_YR_ALIGN="2003"
readonly DATM_HIST_YR_START="2003"
readonly DATM_HIST_YR_END="2003"
readonly DATM_CO2_TSERIES="20tr"
readonly DATM_PRESAERO="clim_2000"

# L136 forcing: script that points the d2m, t2m, w10, sp streams at the *_30m L136 files
# (from https://github.com/ruthz4/era5, branch l136). Used only when FORCING='l136'.
# l136_streams.sh is expected next to this script (as in the era5 repo); set L136_STREAMS to override
readonly L136_STREAMS="${L136_STREAMS:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/l136_streams.sh}"

# Set paths
readonly CODE_ROOT="/global/cfs/cdirs/e3sm/sprice/e3sm_code/${CHECKOUT}/E3SM"
readonly CASE_ROOT="${SCRATCH:?SCRATCH is not set}/e3sm_scratch/${MACHINE}/${CASE_NAME}"

# Sub-directories (the build directory is set per run type below, so a test and the production
# run never share one; reuse a test executable on purpose with OLD_EXECUTABLE)
readonly CASE_ARCHIVE_DIR=${CASE_ROOT}/archive

# Processor layout: NNODES nodes, 128 tasks per node, for CPL, ATM, LND and ROF.
# The layout letter in 'run' (XS, S, M, L) is only passed to create_newcase; the task counts
# come from NNODES. The reference case used 8 nodes.
readonly NNODES=8

# Define type of run
#  short tests: 'XS_1x10_ndays', 'XS_2x5_ndays', 'S_1x10_ndays', 'M_1x5_ndays', 'L_1x10_ndays'
#  or 'production' for full simulation

readonly run='M_1x5_ndays'      # 5 day test on the M layout (8 nodes)
#readonly run='production'      # June to August 2003

if [[ "${run}" != "production" ]]; then
  echo "setting up Short test simulations: ${run}"
  # Short test simulations
  tmp=($(echo $run | tr "_" " "))
  layout=${tmp[0]}
  units=${tmp[2]}
  resubmit=$(( ${tmp[1]%%x*} -1 ))
  length=${tmp[1]##*x}

  readonly CASE_SCRIPTS_DIR=${CASE_ROOT}/tests/${run}/case_scripts
  readonly CASE_RUN_DIR=${CASE_ROOT}/tests/${run}/run
  readonly CASE_BUILD_DIR=${CASE_ROOT}/tests/${run}/build
  readonly PELAYOUT=${layout}
  readonly WALLTIME="0:30:00"
  readonly STOP_OPTION=${units}
  readonly STOP_N=${length}
  readonly REST_OPTION=${STOP_OPTION}
  readonly REST_N=${STOP_N}
  readonly RESUBMIT=${resubmit}
  readonly DO_SHORT_TERM_ARCHIVING=false

else
  echo "setting up ${run}"
  # Production simulation: June to August 2003
  readonly CASE_SCRIPTS_DIR=${CASE_ROOT}/case_scripts
  readonly CASE_RUN_DIR=${CASE_ROOT}/run
  readonly CASE_BUILD_DIR=${CASE_ROOT}/build
  readonly PELAYOUT="M"
  readonly WALLTIME="1:00:00"
  readonly STOP_OPTION="nmonths"
  readonly STOP_N="3"
  readonly REST_OPTION="nmonths"
  readonly REST_N="3"
  readonly RESUBMIT="0"
  readonly DO_SHORT_TERM_ARCHIVING=false
fi

# Coupler history
readonly HIST_OPTION="nmonths"
readonly HIST_N="1"

# Leave empty (unless you understand what it does)
# To reuse an executable built with the same code, compset and build options, set it here and set
# do_case_build=false; e.g. for production after the 5 day test:
#   ${CASE_ROOT}/tests/M_1x5_ndays/build/e3sm.exe
readonly OLD_EXECUTABLE=""

# --- Toggle flags for what to do ----
do_fetch_code=false
do_create_newcase=true
do_case_setup=true
do_case_build=true
do_case_submit=true

# --- Now, do the work ---

# Make directories created by this script world-readable
umask 022

# Check paths, permissions and environment before anything is created
preflight_checks

# Fetch code from Github
fetch_code

# Create case
create_newcase

# Custom PE layout
custom_pelayout

# Configure runtime options (start date, run type, reference case) before setup,
# so case.setup, the namelists and the checks below all see the final initialization
runtime_options

# Setup
case_setup

# Forcing streams (L136 or default)
forcing_streams

# Build
case_build

# Check the final configuration: run type, start date, initial file, forcing streams
check_config

# Copy script into case_script directory for provenance
copy_script

# Submit
case_submit

# All done
echo $'\n----- All done -----\n'

}

# =======================
# Custom user_nl settings
# =======================

user_nl() {

# Start from the reference case's user_nl files, so ELM settings (deep firn, snow layers,
# albedo, surface data, deposition streams, history fields) match sprice's run
for f in user_nl_elm user_nl_mosart user_nl_cpl user_nl_datm; do
    if [ -f ${REF_CASE_SCRIPTS}/${f} ]; then
        cp ${REF_CASE_SCRIPTS}/${f} ${f}
    fi
done

# h0: monthly means (as in the reference case); h1: 6 hourly instantaneous forcing as seen by ELM
python3 - << 'PYEOF'
s = open('user_nl_elm').read().splitlines()
s = [l for l in s if not l.strip().startswith(('hist_mfilt', 'hist_nhtfrq', 'hist_avgflag_pertape', 'hist_fincl2', 'finidat'))]
open('user_nl_elm', 'w').write('\n'.join(s) + '\n')
PYEOF

cat << EOF >> user_nl_elm
 hist_fincl2 = 'QBOT','TBOT','PBOT','WIND'
 hist_avgflag_pertape = 'A','I'
 hist_nhtfrq = 0,-6
 hist_mfilt  = 1,124
EOF

# Initial land state: the reference case state (hybrid start only, checked in preflight_checks)
if [ "${MODEL_START_TYPE,,}" == "hybrid" ]; then
    echo " finidat = \"${ELM_INIT_FILE}\"" >> user_nl_elm
fi

}

# =====================================
# Customize MPAS stream files if needed
# =====================================

patch_mpas_streams() {

echo

}

# =====================================================
# Custom PE layout: custom-N where N is number of nodes
# =====================================================

custom_pelayout(){

if [[ ${PELAYOUT} == custom-* ]];
then
    echo 'ERROR: custom PE layouts are not set up for pm-cpu in this script; use M'
    exit 400
fi

}

# =====================================================
# Forcing streams: L136 or default
# =====================================================

forcing_streams() {

    echo $'\n----- Forcing streams: '${FORCING}' -----\n'
    pushd ${CASE_SCRIPTS_DIR}
    # Remove only the four streams this script may change, so a reused case can never keep
    # L136 streams from an earlier setup when the default forcing is wanted (or the reverse)
    rm -f user_datm.streams.txt.ERA56HR.d2m user_datm.streams.txt.ERA56HR.t2m \
          user_datm.streams.txt.ERA56HR.w10 user_datm.streams.txt.ERA56HR.sp
    if [ "${FORCING}" == "l136" ]; then
        # Reads the forcing years from the case and checks that every L136 file exists;
        # prints each stream's mapping, directory, number of L136 files and default files left (0)
        ${L136_STREAMS}
    else
        ./preview_namelists > /dev/null
        echo 'Default forcing: d2m, t2m, w10, sp streams left as CIME writes them'
    fi
    popd
}

# =====================================================
# Checks
# =====================================================

preflight_checks() {

    echo $'\n----- Preflight checks -----\n'
    if [ "${CIME_MODEL}" == "ENVIRONMENT_RUNNING_E3SM_UNIFIED_USE_ANOTHER_TERMINAL" ]; then
        echo 'ERROR: E3SM-Unified is loaded; log in again without it, then "module load python"'
        exit 10
    fi
    if [ "${MODEL_START_TYPE,,}" != "hybrid" ]; then
        echo 'ERROR: MODEL_START_TYPE = '${MODEL_START_TYPE}'; only hybrid is supported by this script'
        exit 15
    fi
    if [ "${FORCING}" != "l136" ] && [ "${FORCING}" != "default" ]; then
        echo 'ERROR: FORCING = '${FORCING}' must be l136 or default'
        exit 11
    fi
    # External dependencies (sprice's code, reference case and spin-up state): must exist and be readable
    local need=( "${CODE_ROOT}/cime/scripts/create_newcase" "${REF_CASE_SCRIPTS}/user_nl_elm"
                 "${RUN_REFDIR}" "${ELM_INIT_FILE}" )
    for f in "${need[@]}"; do
        if [ ! -r "${f}" ]; then
            echo 'ERROR: cannot read '${f}
            exit 12
        fi
    done
    if [ "${FORCING}" == "l136" ] && [ ! -x "${L136_STREAMS}" ]; then
        echo 'ERROR: $L136_STREAMS = '${L136_STREAMS}' not found or not executable'
        exit 13
    fi
    if [ "${do_create_newcase,,}" == "true" ] && [ -e "${CASE_SCRIPTS_DIR}" ]; then
        echo 'ERROR: '${CASE_SCRIPTS_DIR}' already exists; remove it or set do_create_newcase=false'
        exit 14
    fi
    echo 'OK: environment, paths and permissions'
}

check_config() {

    echo $'\n----- Final configuration -----\n'
    pushd ${CASE_SCRIPTS_DIR}
    ./preview_namelists > /dev/null
    ./xmlquery RUN_TYPE,RUN_STARTDATE,STOP_OPTION,STOP_N,RUN_REFCASE,RUN_REFDATE,GET_REFCASE,DATM_CLMNCEP_YR_START,DATM_CLMNCEP_YR_END,PROJECT,JOB_QUEUE
    grep -E "^ *finidat" CaseDocs/lnd_in || echo "  finidat: not set in lnd_in"
    grep -E "hist_fincl2|hist_nhtfrq|hist_mfilt" CaseDocs/lnd_in || echo "  h1 history settings: not found in lnd_in"

    # The forcing actually listed in the stream files must match FORCING
    local bad=0
    for pair in d2m:q:shum t2m:t:tbot w10:w:wind sp:p:pbot; do
        IFS=: read stream l136var datmvar <<< "${pair}"
        local f=CaseDocs/datm.streams.txt.ERA56HR.${stream}
        local fld=$(sed -n '/<fieldInfo>/,/<\/fieldInfo>/p' ${f})
        local nl136=$(echo "${fld}" | grep -c 'L136' || true)
        local ndef=$(echo "${fld}" | grep -c 'c2018' || true)
        if [ "${FORCING}" == "l136" ]; then
            echo "${fld}" | grep -qE "\b${l136var}[[:space:]]+${datmvar}\b" && [ ${ndef} -eq 0 ] && [ ${nl136} -gt 0 ] || bad=1
        else
            [ ${nl136} -eq 0 ] && [ ${ndef} -gt 0 ] || bad=1
        fi
        printf "  %-4s  L136 files: %-4s  default files: %s\n" ${stream} ${nl136} ${ndef}
    done
    if [ ${bad} -ne 0 ]; then
        echo 'ERROR: the forcing streams do not match FORCING = '${FORCING}'; not submitting'
        exit 60
    fi
    echo 'OK: forcing streams match FORCING = '${FORCING}
    popd
}

######################################################
### Most users won't need to change anything below ###
######################################################

#-----------------------------------------------------
fetch_code() {

    if [ "${do_fetch_code,,}" != "true" ]; then
        echo $'\n----- Skipping fetch_code -----\n'
        return
    fi

    echo $'\n----- Starting fetch_code -----\n'
    local path=${CODE_ROOT}
    local repo=E3SM

    echo "Cloning $repo repository branch $BRANCH under $path"
    if [ -d "${path}" ]; then
        echo "ERROR: Directory already exists. Not overwriting"
        exit 20
    fi
    mkdir -p ${path}
    pushd ${path}

    # This will put repository, with all code
    git clone git@github.com:E3SM-Project/${repo}.git .

    # Check out desired branch
    git checkout ${BRANCH}

    # Custom addition
    if [ "${CHERRY}" != "" ]; then
        echo ----- WARNING: adding git cherry-pick -----
        for commit in "${CHERRY[@]}"
        do
            echo ${commit}
            git cherry-pick ${commit}
        done
        echo -------------------------------------------
    fi

    # Bring in all submodule components
    git submodule update --init --recursive

    popd
}

#-----------------------------------------------------
create_newcase() {

    if [ "${do_create_newcase,,}" != "true" ]; then
        echo $'\n----- Skipping create_newcase -----\n'
        return
    fi

    echo $'\n----- Starting create_newcase -----\n'

    if [[ ${PELAYOUT} == custom-* ]];
    then
        layout="M" # temporary placeholder for create_newcase
    else
        layout=${PELAYOUT}

    fi

    # Base arguments
    args=" --case ${CASE_NAME} \
        --output-root ${CASE_ROOT} \
        --script-root ${CASE_SCRIPTS_DIR} \
        --handle-preexisting-dirs u \
        --compset ${COMPSET} \
        --res ${RESOLUTION} \
        --machine ${MACHINE} \
        --walltime ${WALLTIME} \
        --pecount ${PELAYOUT} \
        --driver moab"

    # Optional arguments
    if [ ! -z "${PROJECT}" ]; then
      args="${args} --project ${PROJECT}"
    fi
    if [ ! -z "${CASE_GROUP}" ]; then
      args="${args} --case-group ${CASE_GROUP}"
    fi
    if [ ! -z "${QUEUE}" ]; then
      args="${args} --queue ${QUEUE}"
    fi

    if ! ${CODE_ROOT}/cime/scripts/create_newcase ${args}; then
      echo $'\nNote: if create_newcase failed because sub-directory already exists:'
      echo $'  * delete old case_script sub-directory'
      echo $'  * or set do_newcase=false\n'
      exit 35
    fi

}

#-----------------------------------------------------
case_setup() {

    if [ "${do_case_setup,,}" != "true" ]; then
        echo $'\n----- Skipping case_setup -----\n'
        return
    fi

    echo $'\n----- Starting case_setup -----\n'
    pushd ${CASE_SCRIPTS_DIR}

    # Setup some CIME directories
    ./xmlchange EXEROOT=${CASE_BUILD_DIR}
    ./xmlchange RUNDIR=${CASE_RUN_DIR}

    # Short term archiving
    ./xmlchange DOUT_S=${DO_SHORT_TERM_ARCHIVING^^}
    ./xmlchange DOUT_S_ROOT=${CASE_ARCHIVE_DIR}

    # Build with COSP, except for a data atmosphere (datm)
    if [ `./xmlquery --value COMP_ATM` == "datm"  ]; then
      echo $'\nThe specified configuration uses a data atmosphere, so cannot activate COSP simulator\n'
    else
      echo $'\nConfiguring E3SM to use the COSP simulator\n'
      ./xmlchange --id CAM_CONFIG_OPTS --append --val='-cosp'
    fi

    # csz: Initiate Multiple Elevation Classes (MECs) in ELM non-GLC configuration
    ./xmlchange GLC_NEC=10

    # I-case forced by ERA5 data
    ./xmlchange DATM_MODE=${DATM_MODE}
    ./xmlchange DATM_CLMNCEP_YR_ALIGN=${DATM_HIST_YR_ALIGN}
    ./xmlchange DATM_CLMNCEP_YR_START=${DATM_HIST_YR_START}
    ./xmlchange DATM_CLMNCEP_YR_END=${DATM_HIST_YR_END}
    ./xmlchange DATM_CO2_TSERIES=${DATM_CO2_TSERIES}
    ./xmlchange DATM_PRESAERO=${DATM_PRESAERO}

    # Ensure compatibility with fully coupled B-case
    ./xmlchange ELM_FORCE_COLDSTART="off"
    ./xmlchange ROF_NCPL=8
    ./xmlchange CCSM_BGC="CO2A"
    ./xmlchange ELM_CO2_TYPE="diagnostic"
    ./xmlchange BARRIER_OPTION="never"
    ./xmlchange --id ELM_BLDNML_OPTS --append --val='-bgc bgc -nutrient cnp -nutrient_comp_pathway rd -soil_decomp ctc -methane -solar_rad_scheme top'

    # PELAYOUT for I-Case
    ./xmlchange NTASKS=1
    ./xmlchange NTHRDS=1
    ./xmlchange ROOTPE=0
    ./xmlchange MAX_MPITASKS_PER_NODE=128
    ./xmlchange MAX_TASKS_PER_NODE=128

    # Node count times 128 tasks per node on Perlmutter CPU
    local ntasks=$(( NNODES * 128 ))
    ./xmlchange CPL_NTASKS=${ntasks}
    ./xmlchange ATM_NTASKS=${ntasks}
    ./xmlchange LND_NTASKS=${ntasks}
    ./xmlchange ROF_NTASKS=${ntasks}

    # Extracts input_data_dir in case it is needed for user edits to the namelist later
    local input_data_dir=`./xmlquery DIN_LOC_ROOT --value`

    # Custom user_nl
    user_nl

    # Finally, run CIME case.setup
    ./case.setup --reset

    # Job queue and project. CHARGE_ACCOUNT is not overridden: CIME derives the account from
    # PROJECT, and setting it to the queue name ("regular") would charge a nonexistent account.
    ./xmlchange --force JOB_QUEUE=${job_queue}
    ./xmlchange PROJECT=${PROJECT}

    popd
}

#-----------------------------------------------------
case_build() {

    pushd ${CASE_SCRIPTS_DIR}

    # do_case_build = false
    if [ "${do_case_build,,}" != "true" ]; then

        echo $'\n----- case_build -----\n'

        if [ "${OLD_EXECUTABLE}" == "" ]; then
            # Use previously built executable, make sure it exists
            if [ -x ${CASE_BUILD_DIR}/e3sm.exe ]; then
                echo 'Skipping build because $do_case_build = '${do_case_build}
            else
                echo 'ERROR: $do_case_build = '${do_case_build}' but no executable exists for this case.'
                exit 297
            fi
        else
            # If absolute pathname exists and is executable, reuse pre-exiting executable
            if [ -x ${OLD_EXECUTABLE} ]; then
                echo 'Using $OLD_EXECUTABLE = '${OLD_EXECUTABLE}
                mkdir -p ${CASE_BUILD_DIR}
                cp -fp ${OLD_EXECUTABLE} ${CASE_BUILD_DIR}/
            else
                echo 'ERROR: $OLD_EXECUTABLE = '$OLD_EXECUTABLE' does not exist or is not an executable file.'
                exit 297
            fi
        fi
        echo 'WARNING: Setting BUILD_COMPLETE = TRUE.  This is a little risky, but trusting the user.'
        ./xmlchange BUILD_COMPLETE=TRUE

    # do_case_build = true
    else

        echo $'\n----- Starting case_build -----\n'

        # Turn on debug compilation option if requested
        if [ "${DEBUG_COMPILE^^}" == "TRUE" ]; then
            ./xmlchange DEBUG=${DEBUG_COMPILE^^}
        fi

        # Run CIME case.build
        ./case.build

    fi

    # Some user_nl settings won't be updated to *_in files under the run directory
    # Call preview_namelists to make sure *_in and user_nl files are consistent.
    echo $'\n----- Preview namelists -----\n'
    ./preview_namelists

    popd
}

#-----------------------------------------------------
runtime_options() {

    echo $'\n----- Starting runtime_options -----\n'
    pushd ${CASE_SCRIPTS_DIR}

    # Set simulation start date
    ./xmlchange RUN_STARTDATE=${START_DATE}

    # Segment length
    ./xmlchange STOP_OPTION=${STOP_OPTION,,},STOP_N=${STOP_N}

    # Restart frequency
    ./xmlchange REST_OPTION=${REST_OPTION,,},REST_N=${REST_N}

    # Coupler history
    ./xmlchange HIST_OPTION=${HIST_OPTION,,},HIST_N=${HIST_N}

    # Coupler budgets (always on)
    ./xmlchange BUDGETS=TRUE

    # Set resubmissions
    if (( RESUBMIT > 0 )); then
        ./xmlchange RESUBMIT=${RESUBMIT}
    fi

    # Run type
    # Start from default of user-specified initial conditions
    if [ "${MODEL_START_TYPE,,}" == "initial" ]; then
        ./xmlchange RUN_TYPE="startup"
        ./xmlchange CONTINUE_RUN="FALSE"

    # Continue existing run
    elif [ "${MODEL_START_TYPE,,}" == "continue" ]; then
        ./xmlchange CONTINUE_RUN="TRUE"
        echo "Prepare the restart files - copy restart-point files over to ../run for the relocated case"

    elif [ "${MODEL_START_TYPE,,}" == "branch" ] || [ "${MODEL_START_TYPE,,}" == "hybrid" ]; then
        ./xmlchange RUN_TYPE=${MODEL_START_TYPE,,}
        ./xmlchange GET_REFCASE=${GET_REFCASE}
        ./xmlchange RUN_REFDIR=${RUN_REFDIR}
        ./xmlchange RUN_REFCASE=${RUN_REFCASE}
        ./xmlchange RUN_REFDATE=${RUN_REFDATE}
        echo 'Warning: $MODEL_START_TYPE = '${MODEL_START_TYPE}
        echo '$RUN_REFDIR = '${RUN_REFDIR}
        echo '$RUN_REFCASE = '${RUN_REFCASE}
        echo '$RUN_REFDATE = '${RUN_REFDATE}
        echo '$RUN_STARTDATE = '${START_DATE}
    else
        echo 'ERROR: $MODEL_START_TYPE = '${MODEL_START_TYPE}' is unrecognized. Exiting.'
        exit 380
    fi

    # Patch mpas streams files
    patch_mpas_streams

    popd
}

#-----------------------------------------------------
case_submit() {

    if [ "${do_case_submit,,}" != "true" ]; then
        echo $'\n----- Skipping case_submit -----\n'
        return
    fi

    echo $'\n----- Starting case_submit -----\n'
    pushd ${CASE_SCRIPTS_DIR}

    # Run CIME case.submit
    ./case.submit

    popd
}

#-----------------------------------------------------
copy_script() {

    echo $'\n----- Saving run script for provenance -----\n'

    local script_provenance_dir=${CASE_SCRIPTS_DIR}/run_script_provenance
    mkdir -p ${script_provenance_dir}
    local this_script_name=`basename $0`
    local script_provenance_name=${this_script_name}.`date +%Y%m%d-%H%M%S`
    cp -vp "$0" ${script_provenance_dir}/${script_provenance_name}

}

#-----------------------------------------------------
# Silent versions of popd and pushd
pushd() {
    command pushd "$@" > /dev/null
}
popd() {
    command popd "$@" > /dev/null
}

# Now, actually run the script
#-----------------------------------------------------
main
