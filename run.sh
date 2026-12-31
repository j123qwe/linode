#!/bin/bash

#Last Update: 2026-12-24
#Works with bash 3.2+ (macOS default). Requires curl and jq.

##Variables
_SCRIPTDIR=$(cd "$(dirname "$0")" && pwd)
_PACKAGES="curl jq"
_ENV_FILE="${_SCRIPTDIR}/.env"
_PROTECTED_FILE="${_SCRIPTDIR}/.protected"
_API="https://api.linode.com/v4"
_US=$'\037' #Field separator for API data
_MINCOLS=70
_MINROWS=20
_UI=0
_WORK=""

##Startup
cd "${_SCRIPTDIR}" || exit 1

################################################################################
## Terminal
################################################################################

setupLocale(){
	#String lengths must count characters, not bytes, for the layout to line up
	local probe="─"
	[ ${#probe} -eq 1 ] && return
	local loc
	for loc in C.UTF-8 en_US.UTF-8; do
		export LC_ALL=${loc} 2> /dev/null
		[ ${#probe} -eq 1 ] && return
	done
}

setupStyle(){
	_R=$'\033[0m'
	if [ -n "${NO_COLOR}" ]; then
		_BOLD=$'\033[1m'; _DIM=""; _ACC=$'\033[1m'; _OK=""; _WARN=""; _BAD=$'\033[1m'
		_BAR=$'\033[7m'; _PILL=$'\033[7m'
	else
		_BOLD=$'\033[1m'
		_DIM=$'\033[38;5;244m'
		_ACC=$'\033[38;5;36m'
		_OK=$'\033[38;5;35m'
		_WARN=$'\033[38;5;172m'
		_BAD=$'\033[38;5;167m'
		_BAR=$'\033[48;5;36m\033[38;5;16m'
		_PILL=$'\033[48;5;36m\033[38;5;16m\033[1m'
	fi
	printf -v _SP '%600s' ''
	_HL=${_SP// /─}
}

uiStart(){
	_UI=1
	_STTY=$(stty -g)
	uiResume
}

uiResume(){
	stty -echo -icanon -icrnl -ixon min 0 time 10
	printf '\033[?1049h\033[?25l\033[?7l\033[2J'
	_COLS=0
	_KB=""
	uiSize
}

uiSuspend(){
	printf '\033[0m\033[?7h\033[?25h\033[?1049l'
	stty "${_STTY}"
}

cleanup(){
	if [ "${_UI}" -eq 1 ]; then
		_UI=0
		uiSuspend
	fi
	stopProxies
	[ -n "${_WORK}" ] && rm -rf "${_WORK}"
}

#Returns 0 when the size changed
uiSize(){
	local size r c
	size=$(stty size 2> /dev/null)
	r=${size% *}; c=${size#* }
	[ "${r:-0}" -gt 0 ] 2> /dev/null || { r=24; c=80; }
	[ "${r}" = "${_ROWS}" ] && [ "${c}" = "${_COLS}" ] && return 1
	_ROWS=${r}; _COLS=${c}
	return 0
}

#Reads one key into _KEY. TICK means nothing was pressed for a second.
readKey(){
	if [ -z "${_KB}" ]; then
		_KB=$(dd bs=64 count=1 2> /dev/null | LC_ALL=C tr '\177' '\010'; printf x)
		_KB=${_KB%x}
	fi
	local n=1
	case "${_KB}" in
		'') _KEY=TICK; n=0;;
		$'\033[A'*|$'\033OA'*) _KEY=UP; n=3;;
		$'\033[B'*|$'\033OB'*) _KEY=DOWN; n=3;;
		$'\033[C'*|$'\033OC'*) _KEY=RIGHT; n=3;;
		$'\033[D'*|$'\033OD'*) _KEY=LEFT; n=3;;
		$'\033[H'*|$'\033OH'*) _KEY=HOME; n=3;;
		$'\033[F'*|$'\033OF'*) _KEY=END; n=3;;
		$'\033[1~'*) _KEY=HOME; n=4;;
		$'\033[4~'*) _KEY=END; n=4;;
		$'\033[5~'*) _KEY=PGUP; n=4;;
		$'\033[6~'*) _KEY=PGDN; n=4;;
		$'\033') _KEY=ESC;;
		$'\033'*) _KEY=UNKNOWN; n=${#_KB};;
		$'\r'*|$'\n'*) _KEY=ENTER;;
		$'\b'*) _KEY=BS;;
		$'\t'*) _KEY=TAB;;
		$'\025'*) _KEY=CLEAR;;
		*) _KEY=${_KB:0:1};;
	esac
	_KB=${_KB:${n}}
}

#pad TEXT WIDTH -> _P, exactly WIDTH characters
pad(){
	local s=$1 w=$2
	if [ "${w}" -le 0 ]; then _P=""; return; fi
	[ ${#s} -gt "${w}" ] && s="${s:0:$((w - 1))}…"
	_P="${s}${_SP:0:$((w - ${#s}))}"
}

#Adds text at ROW COL to the frame. Frames are printed in one go to avoid flicker.
put(){
	_F+=$'\033['"$1;$2H$3"
}

flush(){
	printf '%s' "${_F}"
	_F=""
}

################################################################################
## Dialogs
################################################################################

#frame ROW COL WIDTH HEIGHT TITLE HINT COLOR
frame(){
	local r=$1 c=$2 w=$3 h=$4 title=" $5 " hint=$6 color=${7:-${_ACC}} i
	[ ${#title} -gt $((w - 6)) ] && title="${title:0:$((w - 6))}"
	put "${r}" "${c}" "${color}╭─${_R}${_BOLD}${title}${_R}${color}${_HL:0:$((w - 3 - ${#title}))}╮${_R}"
	for ((i = 1; i < h - 1; i++)); do
		put $((r + i)) "${c}" "${color}│${_R}${_SP:0:$((w - 2))}${color}│${_R}"
	done
	if [ -n "${hint}" ]; then
		hint=" ${hint} "
		[ ${#hint} -gt $((w - 6)) ] && hint="${hint:0:$((w - 6))}"
		put $((r + h - 1)) "${c}" "${color}╰${_HL:0:$((w - 3 - ${#hint}))}${_R}${_DIM}${hint}${_R}${color}─╯${_R}"
	else
		put $((r + h - 1)) "${c}" "${color}╰${_HL:0:$((w - 2))}╯${_R}"
	fi
}

#modal WIDTH HEIGHT TITLE HINT COLOR -> _MR _MC _MW _MH
modal(){
	_MW=$1; _MH=$2
	[ "${_MW}" -gt $((_COLS - 4)) ] && _MW=$((_COLS - 4))
	[ "${_MH}" -gt $((_ROWS - 4)) ] && _MH=$((_ROWS - 4))
	_MR=$(((_ROWS - _MH) / 2)); _MC=$(((_COLS - _MW) / 2 + 1))
	[ "${_MR}" -lt 1 ] && _MR=1
	frame "${_MR}" "${_MC}" "${_MW}" "${_MH}" "$3" "$4" "$5"
}

#modalLine N TEXT STYLE (N starts at 1)
modalLine(){
	[ "$1" -ge $((_MH - 1)) ] && return
	pad "$2" $((_MW - 4))
	put $((_MR + $1)) $((_MC + 2)) "$3${_P}${_R}"
}

#Repaints what is behind a dialog after a resize
backdrop(){
	uiSize || return
	printf '\033[2J'
	drawMain
}

#ask TITLE PROMPT DEFAULT [COLOR] [secret] -> _INPUT. Returns 1 when cancelled.
ask(){
	local title=$1 prompt=$2 color=$4 show
	_INPUT=$3
	while true; do
		modal 64 7 "${title}" "enter accept · esc cancel" "${color}"
		modalLine 2 "${prompt}" "${_DIM}"
		show=${_INPUT}
		[ "$5" = secret ] && show=${show//?/•}
		[ ${#show} -gt $((_MW - 8)) ] && show="…${show: -$((_MW - 9))}"
		modalLine 4 "› ${show}█" "${_BOLD}"
		flush
		readKey
		case "${_KEY}" in
			TICK) backdrop;;
			ESC) return 1;;
			ENTER) return 0;;
			BS) [ -n "${_INPUT}" ] && _INPUT=${_INPUT%?};;
			CLEAR) _INPUT="";;
			[[:print:]]) _INPUT+=${_KEY};;
		esac
	done
}

#confirm TITLE LINES COLOR. LINES is newline separated. Enter picks the
#highlighted button, which starts on Cancel.
confirm(){
	local title=$1 body=$2 color=${3:-${_ACC}} yes=0 n line count w=50
	count=0
	while IFS= read -r line; do
		count=$((count + 1))
		[ $((${#line} + 6)) -gt ${w} ] && w=$((${#line} + 6))
	done <<< "${body}"
	while true; do
		modal ${w} $((count + 6)) "${title}" "y yes · n no" "${color}"
		n=2
		while IFS= read -r line; do
			[ ${n} -lt $((_MH - 3)) ] && modalLine ${n} "${line}"
			n=$((n + 1))
		done <<< "${body}"
		if [ ${yes} -eq 1 ]; then
			put $((_MR + _MH - 2)) $((_MC + 3)) "  Cancel  ${_BAR}${_BOLD}  Yes  ${_R}"
		else
			put $((_MR + _MH - 2)) $((_MC + 3)) "${_BAR}${_BOLD}  Cancel  ${_R}  Yes  "
		fi
		flush
		readKey
		case "${_KEY}" in
			TICK) backdrop;;
			LEFT|RIGHT|TAB) yes=$((1 - yes));;
			y|Y) return 0;;
			n|N|ESC|q) return 1;;
			ENTER) [ ${yes} -eq 1 ]; return;;
		esac
	done
}

#pick TITLE PRESELECTED_ID -> _PICK (id). Items come from _PI (ids) and _PT (texts).
pick(){
	local title=$1 want=$2 filter="" cur=0 top=0 i n h view dirty=1 w=50
	local -a vis
	for ((i = 0; i < ${#_PT[@]}; i++)); do
		[ $((${#_PT[i]} + 8)) -gt ${w} ] && w=$((${#_PT[i]} + 8))
	done
	while true; do
		if [ ${dirty} -eq 1 ]; then
			vis=(); cur=0; top=0
			shopt -s nocasematch
			for ((i = 0; i < ${#_PT[@]}; i++)); do
				if [[ "${_PI[i]} ${_PT[i]}" == *"${filter}"* ]]; then
					[ -z "${filter}" ] && [ "${_PI[i]}" = "${want}" ] && cur=${#vis[@]}
					vis+=("${i}")
				fi
			done
			shopt -u nocasematch
			dirty=0
		fi
		n=${#vis[@]}
		h=$((${#_PT[@]} + 5))
		modal ${w} ${h} "${title}" "type to filter · enter select · esc back"
		view=$((_MH - 4))
		[ ${cur} -lt ${top} ] && top=${cur}
		[ ${cur} -ge $((top + view)) ] && top=$((cur - view + 1))
		if [ -n "${filter}" ]; then
			modalLine 1 "/ ${filter}█  (${n})" "${_ACC}"
		else
			modalLine 1 "/ filter" "${_DIM}"
		fi
		for ((i = 0; i < view && top + i < n; i++)); do
			if [ $((top + i)) -eq ${cur} ]; then
				modalLine $((i + 3)) "› ${_PT[${vis[top + i]}]}" "${_BAR}"
			else
				modalLine $((i + 3)) "  ${_PT[${vis[top + i]}]}"
			fi
		done
		[ ${n} -eq 0 ] && modalLine 3 "  No matches" "${_DIM}"
		flush
		readKey
		case "${_KEY}" in
			TICK) backdrop;;
			UP) [ ${cur} -gt 0 ] && cur=$((cur - 1));;
			DOWN) [ ${cur} -lt $((n - 1)) ] && cur=$((cur + 1));;
			PGUP) cur=$((cur - view)); [ ${cur} -lt 0 ] && cur=0;;
			PGDN) cur=$((cur + view)); [ ${cur} -ge ${n} ] && cur=$((n - 1)); [ ${cur} -lt 0 ] && cur=0;;
			HOME) cur=0;;
			END) [ ${n} -gt 0 ] && cur=$((n - 1));;
			ESC) return 1;;
			ENTER) [ ${n} -gt 0 ] && { _PICK=${_PI[${vis[cur]}]}; return 0; };;
			BS) [ -n "${filter}" ] && { filter=${filter%?}; dirty=1; };;
			CLEAR) filter=""; dirty=1;;
			[[:print:]]) filter+=${_KEY}; dirty=1;;
		esac
	done
}

#pager TITLE FILE
pager(){
	local title=$1 top=0 view i max line style
	local -a lines
	while IFS= read -r line; do lines+=("${line}"); done < "$2"
	while true; do
		modal 100 $((${#lines[@]} + 4)) "${title}" "↑↓ scroll · esc close"
		view=$((_MH - 2)); max=$((${#lines[@]} - view))
		[ ${max} -lt 0 ] && max=0
		[ ${top} -gt ${max} ] && top=${max}
		[ ${top} -lt 0 ] && top=0
		for ((i = 0; i < view && top + i < ${#lines[@]}; i++)); do
			line=${lines[top + i]}; style=""
			case "${line}" in "# "*) line=${line#??}; style="${_ACC}${_BOLD}";; esac
			modalLine $((i + 1)) "${line}" "${style}"
		done
		flush
		readKey
		case "${_KEY}" in
			TICK) backdrop;;
			UP|k) top=$((top - 1));;
			DOWN|j) top=$((top + 1));;
			PGUP) top=$((top - view));;
			PGDN|' ') top=$((top + view));;
			HOME|g) top=0;;
			END|G) top=${max};;
			ESC|ENTER|q) return;;
		esac
	done
}

## Progress log. Outside the TUI (bulk mode) the lines are simply printed.
logStart(){
	_LOG_TITLE=$1; _LOG_TOTAL=$2; _LOG_DONE=0; _LOG_FAIL=0
	_LOG=()
	drawLog
}

report(){
	local mark="·"
	case $1 in ok) mark="✓";; err) mark="✗"; _LOG_FAIL=$((_LOG_FAIL + 1));; esac
	if [ "${_UI}" -eq 1 ]; then
		_LOG+=("${mark} $2")
		drawLog
	elif [ "$1" = err ]; then
		printf '%s\n' "$2" >&2
	else
		printf '%s\n' "$2"
	fi
}

#drawLog [HINT] [OFFSET FROM BOTTOM]
drawLog(){
	[ "${_UI}" -eq 1 ] || return
	local view i start n=${#_LOG[@]} style bar fill
	modal 90 $((_ROWS - 6)) "${_LOG_TITLE}" "${1:-working…}"
	bar=$((_MW - 16)); fill=${bar}
	[ "${_LOG_TOTAL}" -gt 0 ] && fill=$((bar * _LOG_DONE / _LOG_TOTAL))
	put $((_MR + 1)) $((_MC + 2)) "${_ACC}${_HL:0:${fill}}${_R}${_DIM}${_HL:0:$((bar - fill))}${_R} ${_LOG_DONE}/${_LOG_TOTAL}"
	view=$((_MH - 4)); start=$((n - view - ${2:-0}))
	[ ${start} -lt 0 ] && start=0
	for ((i = 0; i < view && start + i < n; i++)); do
		case "${_LOG[start + i]}" in
			✓*) style=${_OK};; ✗*) style=${_BAD};; *) style="";;
		esac
		modalLine $((i + 3)) "${_LOG[start + i]}" "${style}"
	done
	flush
}

logWait(){
	local off=0 max
	while true; do
		max=$((${#_LOG[@]} - (_ROWS - 10)))
		[ ${max} -lt 0 ] && max=0
		[ ${off} -gt ${max} ] && off=${max}
		drawLog "↑↓ scroll · enter close" ${off}
		readKey
		case "${_KEY}" in
			TICK) backdrop;;
			UP) off=$((off + 1));;
			DOWN) [ ${off} -gt 0 ] && off=$((off - 1));;
			ENTER|ESC|q) return;;
		esac
	done
}

################################################################################
## Linode API
################################################################################

#api METHOD PATH [BODY_FILE] [FILTER]. The response lands in ${_WORK}/body.
#Returns 1 and sets _ERR on failure. The token goes through stdin so it does not
#show up in the process list.
api(){
	local method=$1 path=$2 pid i=0 code rc
	local -a args
	local spin='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
	args=(-sS -K - -X "${method}" --connect-timeout 10 --max-time 60 -o "${_WORK}/body" -w '%{http_code}')
	[ -n "$3" ] && args+=(-H "Content-Type: application/json" --data-binary "@$3")
	[ -n "$4" ] && args+=(-H "X-Filter: $4")
	_ERR=""; _HTTP=""
	: > "${_WORK}/body"
	curl "${args[@]}" "${_API}${path}" > "${_WORK}/code" 2> "${_WORK}/err" <<< "header = \"Authorization: Bearer ${_TOKEN}\"" &
	pid=$!
	if [ "${_UI}" -eq 1 ]; then
		while kill -0 ${pid} 2> /dev/null; do
			put $((_ROWS - 2)) 2 "${_ACC}${spin:$((i % 10)):1}${_R} ${_DIM}Talking to Linode…${_R}"$'\033[K'
			flush
			i=$((i + 1))
			sleep 0.1
		done
		put $((_ROWS - 2)) 1 $'\033[K'
		flush
	fi
	wait ${pid}; rc=$?
	if [ ${rc} -ne 0 ]; then
		_ERR=$(head -1 "${_WORK}/err")
		_ERR=${_ERR:-"curl failed (${rc})"}
		return 1
	fi
	code=$(cat "${_WORK}/code"); _HTTP=${code}
	case "${code}" in
		2??) return 0;;
	esac
	_ERR=$(jq -r '[.errors[]? | ((.field // "") | if . == "" then "" else . + ": " end) + .reason] | join("; ")' "${_WORK}/body" 2> /dev/null)
	_ERR="${_ERR:-Unexpected response} (HTTP ${code})"
	return 1
}

#Loads _PI/_PT from the last response. $1 is a jq filter returning [id, text].
loadItems(){
	local id text
	_PI=(); _PT=()
	while IFS=${_US} read -r id text; do
		[ -n "${id}" ] && { _PI+=("${id}"); _PT+=("${text}"); }
	done < <(jq -r "$1"' | map(tostring | gsub("[[:cntrl:]]"; " ")) | join("\u001f")' "${2:-${_WORK}/body}")
}

checkApps(){
	local pkg
	for pkg in ${_PACKAGES}; do
		if ! command -v "${pkg}" > /dev/null; then
			echo "${pkg} is not installed. Exiting..."
			exit 1
		fi
	done
}

checkEnvFile(){
	[ -e "${_ENV_FILE}" ] && return
	echo "The .env file is missing. Run ./run.sh without arguments to create it, or copy .env.example."
	[ -e "${_SCRIPTDIR}/.variables" ] && echo "The .variables file is no longer read. Move its values to .env (see README.md)."
	exit 1
}

#envValue KEY -> _VALUE. The file is parsed, never executed.
envValue(){
	local line value
	_VALUE=""
	while IFS= read -r line || [ -n "${line}" ]; do
		line=${line%$'\r'}
		[[ "${line}" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z0-9_]+)[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
		[ "${BASH_REMATCH[2]}" = "$1" ] || continue
		value=${BASH_REMATCH[3]}
		case "${value}" in
			\"*\"*) value=${value#\"}; value=${value%%\"*};;
			\'*\'*) value=${value#\'}; value=${value%%\'*};;
			\#*) value="";;
			*)
				value=${value%%[[:space:]]#*}
				value=${value%"${value##*[![:space:]]}"};;
		esac
		_VALUE=${value}
	done < "${_ENV_FILE}"
}

#envPrefix NAME -> _PREFIX, for example my-lab becomes MY_LAB
envPrefix(){
	_PREFIX=$(printf '%s' "$1" | LC_ALL=C tr '[:lower:]' '[:upper:]' | LC_ALL=C tr -c 'A-Z0-9' '_')
}

#Fills _ENVIRONMENTS from the ENVIRONMENTS list
listEnvironments(){
	local name
	local -a names
	_ENVIRONMENTS=()
	[ -e "${_ENV_FILE}" ] || return
	envValue ENVIRONMENTS
	IFS=, read -r -a names <<< "${_VALUE}"
	for name in "${names[@]}"; do
		name=${name#"${name%%[![:space:]]*}"}
		name=${name%"${name##*[![:space:]]}"}
		[ -n "${name}" ] && _ENVIRONMENTS+=("${name}")
	done
}

#loadEnvironment NAME. Sets _ERR and returns 1 when it is not usable.
loadEnvironment(){
	local name prefix found=0
	listEnvironments
	for name in "${_ENVIRONMENTS[@]}"; do
		[ "${name}" = "$1" ] && found=1
	done
	if [ ${found} -eq 0 ]; then
		_ERR="Environment $1 is not listed in ENVIRONMENTS in .env"
		return 1
	fi
	envPrefix "$1"; prefix=${_PREFIX}
	envValue "${prefix}_TOKEN"
	if [ -z "${_VALUE}" ]; then
		_ERR="${prefix}_TOKEN is not set in .env"
		return 1
	fi
	_TOKEN=${_VALUE}
	_ENVIRONMENT=$1
	envValue "${prefix}_USERNAME"; _USERNAME=${_VALUE}
	envValue "${prefix}_SSH_KEY"; _KEYNAME=${_VALUE}
	envValue "${prefix}_DNS_TTL"; _TTL=${_VALUE}
	envValue "${prefix}_DEFAULT_REGION"; _DEFAULT_REGION=${_VALUE}
	envValue "${prefix}_DEFAULT_TYPE"; _DEFAULT_TYPE=${_VALUE}
	envValue "${prefix}_DEFAULT_IMAGE"; _DEFAULT_IMAGE=${_VALUE}
}

checkSSH(){
	if [ -n "${_KEYNAME}" ] && [ -f "${_KEYNAME}" ]; then
		chmod 600 "${_KEYNAME}" &> /dev/null
		return 0
	fi
	return 1
}

readProtectedFile(){
	_PROTECTED_IDS=""
	[ -e "${_PROTECTED_FILE}" ] && _PROTECTED_IDS=$(cat "${_PROTECTED_FILE}")
}

isProtected(){
	case " ${_PROTECTED_IDS//[^0-9]/ } " in *" $1 "*) return 0;; esac
	return 1
}

#findDomain NAME sets _DOMAIN and _DOMAINID. Sets _ERR and returns 1 on failure.
findDomain(){
	if ! api GET "/domains?page_size=500"; then
		_ERR="Domain lookup failed: ${_ERR}"
		return 1
	fi
	_DOMAIN=$1
	_DOMAINID=$(jq -r --arg d "$1" '[.data[] | select(.type == "master" and (.domain | ascii_downcase) == ($d | ascii_downcase)) | .id][0] // empty' "${_WORK}/body")
	[ -n "${_DOMAINID}" ] && return 0
	_ERR="Domain $1 was not found in this Linode account"
	return 1
}

#useStackScript FILE takes a StackScript object. Its hostname field is filled in
#per instance; other fields without a default are listed in _SCRIPT_FIELDS.
useStackScript(){
	_STACKSCRIPTID=$(jq -r '.id' "$1")
	_SCRIPT_NAME=$(jq -r '.label' "$1")
	_SCRIPT_HOST=$(jq -r '[.user_defined_fields[]?.name | select(ascii_downcase == "hostname")][0] // empty' "$1")
	_SCRIPT_FIELDS=$(jq -r '.user_defined_fields[]? | select((.name | ascii_downcase) != "hostname" and .default == null) | .name' "$1")
	_SCRIPT_DATA="{}"
}

clearStackScript(){
	_STACKSCRIPTID=""; _SCRIPT_NAME=$1; _SCRIPT_HOST=""; _SCRIPT_FIELDS=""; _SCRIPT_DATA="{}"
}

generatePassword(){
	#Reads a fixed amount so the pipeline always ends
	_PASSWORD=$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9')
	_PASSWORD=${_PASSWORD:0:32}
}

#createDNS LABEL IP
createDNS(){
	jq -n --arg name "$1" --arg ip "$2" --arg ttl "${_TTL}" \
		'{type: "A", name: $name, target: $ip, ttl_sec: ($ttl | tonumber? // 0)}' > "${_WORK}/request"
	if api POST "/domains/${_DOMAINID}/records" "${_WORK}/request"; then
		report ok "DNS record $1.${_DOMAIN} created"
	else
		report err "DNS record $1.${_DOMAIN} failed: ${_ERR}"
	fi
}

#Collects the A records of every domain in the account in ${_WORK}/records
loadDNS(){
	local id name level=err
	: > "${_WORK}/records"
	if ! api GET "/domains?page_size=500"; then
		#A token without access to domains is fine for people who do not use DNS
		case "${_HTTP}" in 401|403) level=info;; esac
		report ${level} "DNS records not checked: ${_ERR}"
		return
	fi
	jq -r '.data[] | select(.type == "master") | "\(.id) \(.domain)"' "${_WORK}/body" > "${_WORK}/domains"
	while read -r id name <&3; do
		if api GET "/domains/${id}/records?page_size=500"; then
			jq -r --arg id "${id}" --arg domain "${name}" '.data[] | select(.type == "A") | [$id, $domain, .id, .name, .target] | map(tostring) | join("\u001f")' "${_WORK}/body" >> "${_WORK}/records"
		else
			report err "DNS records in ${name} not checked: ${_ERR}"
		fi
	done 3< "${_WORK}/domains"
}

#deleteDNS LABEL IP. Needs loadDNS. Only removes records that have the name of
#this instance and still point at its address.
deleteDNS(){
	local domainid domain id name target
	while IFS=${_US} read -r domainid domain id name target <&3; do
		[ "${name}" = "$1" ] && [ "${target}" = "$2" ] || continue
		if api DELETE "/domains/${domainid}/records/${id}"; then
			report ok "DNS record $1.${domain} deleted"
		else
			report err "DNS record $1.${domain} not deleted: ${_ERR}"
		fi
	done 3< "${_WORK}/records"
}

#createInstances creates _LABEL-1.._LABEL-_REPLICAS. The last address ends up in _IP.
createInstances(){
	local n label
	for ((n = 1; n <= _REPLICAS; n++)); do
		label="${_LABEL}-${n}"
		_IP=""
		_PW=${_PASSWORD} _DATA=${_SCRIPT_DATA} jq -n --arg image "${_IMAGE}" --arg user "${_USERNAME}" --arg label "${label}" \
			--arg type "${_TYPE}" --arg region "${_REGION}" --arg fw "${_FIREWALL}" --arg script "${_STACKSCRIPTID}" --arg host "${_SCRIPT_HOST}" '
			{image: $image, root_pass: env._PW, authorized_users: (if $user == "" then [] else [$user] end), booted: true,
			 label: $label, type: $type, region: $region}
			+ (if $fw == "" then {} else {firewall_id: ($fw | tonumber)} end)
			+ (if $script == "" then {} else {stackscript_id: ($script | tonumber), stackscript_data:
				((env._DATA | fromjson) + (if $host == "" then {} else {($host): $label} end))} end)' \
			> "${_WORK}/request"
		if api POST "/linode/instances" "${_WORK}/request"; then
			_IP=$(jq -r '.ipv4[0]' "${_WORK}/body")
			_ID=$(jq -r '.id' "${_WORK}/body")
			report ok "Linode ${label} created (${_IP})"
			[ "${_UPDATE_DNS}" -eq 1 ] && createDNS "${label}" "${_IP}"
		else
			report err "Linode ${label} failed: ${_ERR}"
		fi
		_LOG_DONE=$((_LOG_DONE + 1))
	done
	rm -f "${_WORK}/request"
}

################################################################################
## Main screen
################################################################################

loadInstances(){
	local id label status type region ip4 ip6
	api GET "/linode/instances?page_size=500" || { say err "${_ERR}"; return 1; }
	readProtectedFile
	_I_ID=(); _I_LABEL=(); _I_STATUS=(); _I_TYPE=(); _I_REGION=(); _I_IP4=(); _I_IP6=()
	_RUNNING=0; _BUSY=0
	while IFS=${_US} read -r id label status type region ip4 ip6; do
		[ -z "${id}" ] && continue
		_I_ID+=("${id}"); _I_LABEL+=("${label}"); _I_STATUS+=("${status}"); _I_TYPE+=("${type}")
		_I_REGION+=("${region}"); _I_IP4+=("${ip4}"); _I_IP6+=("${ip6%/128}")
		case "${status}" in
			running) _RUNNING=$((_RUNNING + 1));;
			offline|stopped|billing_suspension) ;;
			*) _BUSY=1;;
		esac
	done < <(jq -r '.data | sort_by(.label)[] | [.id, .label, .status, .type, .region, .ipv4[0], .ipv6] | map(. // "" | tostring) | join("\u001f")' "${_WORK}/body")
	_LOADED=${SECONDS}
	applyFilter
}

applyFilter(){
	local i keep=${_CURID}
	_VIS=(); _CUR=0
	shopt -s nocasematch
	for ((i = 0; i < ${#_I_ID[@]}; i++)); do
		if [[ "${_I_LABEL[i]} ${_I_ID[i]} ${_I_IP4[i]} ${_I_STATUS[i]} ${_I_REGION[i]} ${_I_TYPE[i]}" == *"${_FILTER}"* ]]; then
			[ "${_I_ID[i]}" = "${keep}" ] && _CUR=${#_VIS[@]}
			_VIS+=("${i}")
		fi
	done
	shopt -u nocasematch
}

#say ok|err|info TEXT shows a message under the table
say(){
	case $1 in
		ok) _MSG="${_OK}✓${_R} "; _MSGTEXT=$2;;
		err) _MSG="${_BAD}✗${_R} "; _MSGTEXT=$2;;
		*) _MSG="${_DIM}·${_R} "; _MSGTEXT=$2;;
	esac
}

isSelected(){
	case " ${_SEL} " in *" $1 "*) return 0;; esac
	return 1
}

toggleSelected(){
	if isSelected "$1"; then
		_SEL=" ${_SEL} "; _SEL=${_SEL/ $1 / }
		_SEL=${_SEL# }; _SEL=${_SEL% }
	else
		_SEL="${_SEL:+${_SEL} }$1"
	fi
}

#hints ROW "key label" ...
hints(){
	local row=$1 out="" h
	shift
	for h in "$@"; do out+="${_ACC}${_BOLD}${h%% *}${_R} ${_DIM}${h#* }${_R}  "; done
	put "${row}" 2 "${out}"$'\033[K'
}

drawMain(){
	local inner=$((_COLS - 2)) view i r idx left right id mark status icon color row wl n=${#_VIS[@]} title x
	local w_id=0 w_type=0 w_region=0 w_ip6=0
	if [ "${_COLS}" -lt ${_MINCOLS} ] || [ "${_ROWS}" -lt ${_MINROWS} ]; then
		put 1 1 $'\033[2J'"Please enlarge the terminal to at least ${_MINCOLS}x${_MINROWS}."
		flush
		return
	fi

	#Header
	left="  LINODE  "
	right="${#_I_ID[@]} instances · ${_RUNNING:-0} running "
	#Ports of the running SOCKS proxies
	[ ${#_PX_PORT[@]} -gt 0 ] && right="SOCKS ${_PX_PORT[*]} · ${right}"
	pad "  ${_ENVIRONMENT}" $((_COLS - ${#left} - ${#right} - 2))
	put 1 2 "${_PILL}${left}${_R}${_BOLD}${_P}${_R}${_DIM}${right}${_R}"$'\033[K'

	#Columns appear as the terminal gets wider
	[ ${inner} -ge 68 ] && w_id=11
	[ ${inner} -ge 84 ] && w_region=14
	[ ${inner} -ge 104 ] && w_type=20
	[ ${inner} -ge 140 ] && w_ip6=30
	wl=$((inner - 6 - 16 - 17 - w_id - w_region - w_type - w_ip6))

	title="Instances"
	[ -n "${_FILTER}" ] && title="Instances matching \"${_FILTER}\" (${n})"
	x=""
	if [ -n "${_SEL}" ]; then set -- ${_SEL}; x="$# selected"; fi
	frame 2 1 "${_COLS}" $((_ROWS - 4)) "${title}" "${x}"

	pad "" 6; row=${_P}
	pad "STATUS" 16; row+=${_P}
	pad "LABEL" ${wl}; row+=${_P}
	pad "ID" ${w_id}; row+=${_P}
	pad "REGION" ${w_region}; row+=${_P}
	pad "TYPE" ${w_type}; row+=${_P}
	pad "IPV4" 17; row+=${_P}
	pad "IPV6" ${w_ip6}; row+=${_P}
	put 3 2 "${_DIM}${_BOLD}${row}${_R}"

	view=$((_ROWS - 7))
	[ "${_CUR}" -ge ${n} ] && _CUR=$((n - 1))
	[ "${_CUR}" -lt 0 ] && _CUR=0
	[ "${_CUR}" -lt "${_TOP}" ] && _TOP=${_CUR}
	[ "${_CUR}" -ge $((_TOP + view)) ] && _TOP=$((_CUR - view + 1))
	[ "${_TOP}" -gt $((n - view)) ] && _TOP=$((n - view))
	[ "${_TOP}" -lt 0 ] && _TOP=0
	_CURID=""
	[ ${n} -gt 0 ] && _CURID=${_I_ID[${_VIS[_CUR]}]}
	_VIEW=${view}

	for ((r = 0; r < view && _TOP + r < n; r++)); do
		idx=${_VIS[_TOP + r]}
		id=${_I_ID[idx]}; status=${_I_STATUS[idx]}
		mark=" "; isSelected "${id}" && mark="✓"
		if isProtected "${id}"; then mark+=" ◆"; else mark+="  "; fi
		case "${status}" in
			running) icon="●"; color=${_OK};;
			offline|stopped) icon="○"; color=${_DIM};;
			*) icon="◐"; color=${_WARN};;
		esac
		pad "${icon} ${status}" 16; status=${_P}
		pad "${_I_LABEL[idx]}" $((wl - 1)); row="${_P} "
		pad "${id}" ${w_id}; row+=${_P}
		pad "${_I_REGION[idx]}" ${w_region}; row+=${_P}
		pad "${_I_TYPE[idx]}" ${w_type}; row+=${_P}
		pad "${_I_IP4[idx]}" 17; row+=${_P}
		pad "${_I_IP6[idx]}" ${w_ip6}; row+=${_P}
		if [ $((_TOP + r)) -eq "${_CUR}" ]; then
			put $((4 + r)) 2 "${_BAR} ${mark}  ${status}${row}${_R}"
		else
			put $((4 + r)) 2 " ${_ACC}${mark}${_R}  ${color}${status}${_R}${row}"
		fi
	done
	if [ ${n} -eq 0 ]; then
		if [ -z "${_LOADED}" ]; then
			put 5 5 "${_DIM}Instances not loaded. Press r to retry.${_R}"
		elif [ -n "${_FILTER}" ]; then
			put 5 5 "${_DIM}Nothing matches this filter. Press esc to clear it.${_R}"
		else
			put 5 5 "${_DIM}No instances. Press c to create one or r to refresh.${_R}"
		fi
	fi

	pad "${_MSGTEXT}" $((_COLS - 5))
	put $((_ROWS - 2)) 2 "${_MSG}${_P}"$'\033[K'
	hints $((_ROWS - 1)) "↑↓ move" "space select" "enter view" "/ filter" "a actions" "? help" "q quit"
	if [ "${_COLS}" -ge 90 ]; then
		hints "${_ROWS}" "c create" "s start" "x stop" "d terminate" "o ssh" "k proxy" "i inventory" "e env" "r refresh"
	else
		hints "${_ROWS}" "c create" "s start" "x stop" "d term" "o ssh" "k proxy" "i inv" "e env" "r refresh"
	fi
	flush
}

################################################################################
## Operations
################################################################################

#selectEnvironment [NAME] asks for one when no name is given
selectEnvironment(){
	listEnvironments
	_PI=("${_ENVIRONMENTS[@]}"); _PT=("${_ENVIRONMENTS[@]}")
	if [ -n "$1" ]; then
		_PICK=$1
	elif [ ${#_PI[@]} -eq 1 ]; then
		_PICK=${_PI[0]}
	else
		pick "Select environment" "${_ENVIRONMENT}" || return 1
	fi
	[ "${_PICK}" = "${_ENVIRONMENT}" ] && return 0
	loadEnvironment "${_PICK}" || { say err "${_ERR}"; return 1; }
	_SEL=""; _FILTER=""; _CURID=""; _TOP=0; _CUR=0
	_I_ID=(); _VIS=(); _RUNNING=0; _BUSY=0; _LOADED=""
	say info "Space selects several instances. Press ? for help."
	checkSSH || say err "SSH key not found (${_KEYNAME:-not set}). Connecting will not work."
	drawMain
	loadInstances
	return 0
}

#Offers private keys found in keys/ and ~/.ssh, or a path to type -> _INPUT
selectKey(){
	local file
	_PI=(); _PT=()
	for file in keys/* "${HOME}"/.ssh/*; do
		[ -f "${file}" ] && head -1 "${file}" 2> /dev/null | LC_ALL=C grep -q 'PRIVATE KEY' || continue
		_PI+=("${file}"); _PT+=("${file/#${HOME}/${_TILDE}}")
	done
	_PI+=("type"); _PT+=("Type a path…")
	pick "Private SSH key" "$1" || return 1
	_INPUT=${_PICK}
	[ "${_PICK}" = type ] || return 0
	while true; do
		ask "Private SSH key" "Path, relative paths start in the script directory:" "$1" || return 1
		_INPUT=${_INPUT/#\~\//${HOME}/}
		[ -z "${_INPUT}" ] || [ -f "${_INPUT}" ] && return 0
		drawMain
		confirm "File not found" "${_INPUT} does not exist. Use it anyway?" "${_WARN}" && return 0
	done
}

#envLine KEY VALUE prints a line for .env, quoted when needed
envLine(){
	case "$2" in
		*[[:space:]#\']*) printf '%s="%s"\n' "$1" "$2";;
		*) printf '%s=%s\n' "$1" "$2";;
	esac
}

#Puts the prepared file in place. It holds tokens, so only its owner may read it
writeEnvFile(){
	[ -s "${_WORK}/env" ] || return 1
	(umask 077; cat "${_WORK}/env" > "${_ENV_FILE}") && chmod 600 "${_ENV_FILE}"
}

#saveEnvironment NAME TOKEN USERNAME KEY TTL REGION TYPE IMAGE adds a block to
#.env. The file is created when missing, existing content is kept.
saveEnvironment(){
	local list
	listEnvironments
	list=$(printf '%s,' "${_ENVIRONMENTS[@]}" "$1")
	list=${list#,}; list=${list%,}
	envPrefix "$1"
	{
		if [ -e "${_ENV_FILE}" ]; then
			grep -vE '^[[:space:]]*(export[[:space:]]+)?ENVIRONMENTS[[:space:]]*=' "${_ENV_FILE}"
		else
			echo "# Created by run.sh. See .env.example for all settings. Never commit this file."
		fi
		printf '\n# --- %s ---\n' "$1"
		envLine "${_PREFIX}_TOKEN" "$2"
		envLine "${_PREFIX}_USERNAME" "$3"
		envLine "${_PREFIX}_SSH_KEY" "$4"
		envLine "${_PREFIX}_DNS_TTL" "$5"
		envLine "${_PREFIX}_DEFAULT_REGION" "$6"
		envLine "${_PREFIX}_DEFAULT_TYPE" "$7"
		envLine "${_PREFIX}_DEFAULT_IMAGE" "$8"
	} > "${_WORK}/rest"
	{ envLine ENVIRONMENTS "${list}"; cat "${_WORK}/rest"; } > "${_WORK}/env"
	writeEnvFile
}

#updateEnvironment OLDNAME NAME TOKEN USERNAME KEY TTL REGION TYPE IMAGE changes
#the settings in .env in place. Comments, order and unchanged lines are kept.
updateEnvironment(){
	local old=$1 name=$2 line key exp i n last=-1 list="" oldprefix prefix
	local -a suffixes values before written lines
	shift 2
	values=("$@")
	suffixes=(TOKEN USERNAME SSH_KEY DNS_TTL DEFAULT_REGION DEFAULT_TYPE DEFAULT_IMAGE)
	envPrefix "${old}"; oldprefix=${_PREFIX}
	envPrefix "${name}"; prefix=${_PREFIX}
	for ((i = 0; i < ${#suffixes[@]}; i++)); do
		envValue "${oldprefix}_${suffixes[i]}"; before[i]=${_VALUE}
	done
	listEnvironments
	for key in "${_ENVIRONMENTS[@]}"; do
		[ "${key}" = "${old}" ] && key=${name}
		list+="${list:+,}${key}"
	done
	lines=()
	while IFS= read -r line || [ -n "${line}" ]; do
		if [[ "${line}" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z0-9_]+)[[:space:]]*= ]]; then
			exp=${BASH_REMATCH[1]}; key=${BASH_REMATCH[2]}
			if [ "${key}" = ENVIRONMENTS ] && [ "${old}" != "${name}" ]; then
				line="${exp}$(envLine ENVIRONMENTS "${list}")"
			fi
			for ((i = 0; i < ${#suffixes[@]}; i++)); do
				#Leftovers of a removed environment would override the renamed one
				[ "${prefix}" != "${oldprefix}" ] && [ "${key}" = "${prefix}_${suffixes[i]}" ] && line="#${line}"
				[ "${key}" = "${oldprefix}_${suffixes[i]}" ] || continue
				last=${#lines[@]}
				if [ "${values[i]}" != "${before[i]}" ] || [ "${prefix}" != "${oldprefix}" ]; then
					line="${exp}$(envLine "${prefix}_${suffixes[i]}" "${values[i]}")"
				fi
				written[i]=1
				break
			done
		elif [ "${line}" = "# --- ${old} ---" ]; then
			line="# --- ${name} ---"
		fi
		lines+=("${line}")
	done < "${_ENV_FILE}"
	[ ${last} -lt 0 ] && last=$((${#lines[@]} - 1))
	for ((n = 0; n < ${#lines[@]}; n++)); do
		printf '%s\n' "${lines[n]}"
		[ ${n} -eq ${last} ] || continue
		#Settings that were not in the file yet go below the others
		for ((i = 0; i < ${#suffixes[@]}; i++)); do
			[ -z "${written[i]}" ] && [ -n "${values[i]}" ] && envLine "${prefix}_${suffixes[i]}" "${values[i]}"
		done
	done > "${_WORK}/env"
	writeEnvFile
}

#Form that adds an environment to .env, or changes environment NAME when given.
#Returns 1 when cancelled.
setupEnvironment(){
	local cur=0 i n note="" bad="" name="" token="" user="" key="" ttl="" body show title="Add environment"
	local oldtoken=${_TOKEN} edit=$1 prompt
	local -a names values save
	save=(saveEnvironment)
	[ -e "${_ENV_FILE}" ] || title="Welcome! Let's create your .env file"
	_REGION=""; _TYPE=""; _IMAGE=""
	if [ -n "${edit}" ]; then
		title="Edit environment"; name=${edit}
		save=(updateEnvironment "${edit}")
		envPrefix "${edit}"
		envValue "${_PREFIX}_TOKEN"; token=${_VALUE}
		envValue "${_PREFIX}_USERNAME"; user=${_VALUE}
		envValue "${_PREFIX}_SSH_KEY"; key=${_VALUE}
		envValue "${_PREFIX}_DNS_TTL"; ttl=${_VALUE}
		envValue "${_PREFIX}_DEFAULT_REGION"; _REGION=${_VALUE}
		envValue "${_PREFIX}_DEFAULT_TYPE"; _TYPE=${_VALUE}
		envValue "${_PREFIX}_DEFAULT_IMAGE"; _IMAGE=${_VALUE}
	fi
	names=("Name" "API token" "Username" "SSH key" "DNS TTL" "Region" "Type" "Image")
	n=${#names[@]}
	while true; do
		show=""
		[ -n "${token}" ] && show="set, ends in ${token: -4}"
		values=("${name}" "${show}" "${user}" "${key/#${HOME}/${_TILDE}}" "${ttl}" "${_REGION}" "${_TYPE}" "${_IMAGE}")
		modal 76 $((n + 8)) "${title}" "↑↓ move · enter edit · backspace clear · esc cancel"
		for ((i = 0; i < n; i++)); do
			pad "${names[i]}" 14
			body="${_P}${values[i]}"
			if [ -z "${values[i]}" ]; then
				if [ ${i} -lt 2 ]; then body+="required"; else body+="optional"; fi
			fi
			if [ ${i} -eq ${cur} ]; then modalLine $((i + 2)) "› ${body}" "${_BAR}"
			elif [ -z "${values[i]}" ]; then modalLine $((i + 2)) "  ${body}" "${_DIM}"
			else modalLine $((i + 2)) "  ${body}"; fi
		done
		if [ ${cur} -eq ${n} ]; then modalLine $((n + 3)) "› Save" "${_BAR}${_BOLD}"; else modalLine $((n + 3)) "  Save" "${_ACC}${_BOLD}"; fi
		if [ -n "${note}" ]; then modalLine $((n + 5)) "${note}" "${_BAD}"
		else
			case "${names[cur]}" in
				Name) body="A name for this Linode account, such as Personal or Work";;
				"API token") body="Create one at cloud.linode.com/profile/tokens";;
				Username) body="Your cloud.linode.com login. Its SSH keys go on new instances";;
				"SSH key") body="Private key used to connect to instances";;
				"DNS TTL") body="Seconds. Leave empty for the Linode default";;
				Region|Type|Image) body="Preselected when you create instances";;
				*) body="Saved in .env in the script directory";;
			esac
			modalLine $((n + 5)) "${body}" "${_DIM}"
		fi
		flush
		readKey
		[ "${_KEY}" != TICK ] && note=""
		case "${_KEY}" in
			TICK) backdrop;;
			UP) [ ${cur} -gt 0 ] && cur=$((cur - 1));;
			DOWN|TAB) [ ${cur} -lt ${n} ] && cur=$((cur + 1));;
			ESC) _TOKEN=${oldtoken}; say info "Cancelled"; return 1;;
			BS)
				case "${names[cur]}" in
					Name) name="";; "API token") token="";; Username) user="";; "SSH key") key="";;
					"DNS TTL") ttl="";; Region) _REGION="";; Type) _TYPE="";; Image) _IMAGE="";;
				esac;;
			ENTER|' ')
				_MSG=""; _MSGTEXT=""; _TOKEN=${token}
				case "${names[cur]:-Save}" in
					Name) ask "Name" "Name of this environment:" "${name}" && name=${_INPUT};;
					"API token")
						prompt="Paste your Linode Personal Access Token:"
						[ -n "${token}" ] && prompt="Paste a new token, or leave empty to keep this one:"
						if ask "API token" "${prompt}" "" "" secret && [ -n "${_INPUT}" ]; then
							token=${_INPUT//[[:space:]]/}; _TOKEN=${token}; bad=""
							if [[ "${token}" == *[\"\\]* ]]; then
								token=""; note="A token cannot contain quotes or backslashes"
							elif ! api GET "/linode/instances?page_size=25"; then
								bad=${_ERR}; note="Token check failed: ${_ERR}"
							elif [ -z "${user}" ] && api GET "/profile"; then
								#Needs access to the account, so it stays empty for limited tokens
								user=$(jq -r '.username // empty' "${_WORK}/body")
							fi
						fi;;
					Username) ask "Username" "Your cloud.linode.com login:" "${user}" && user=${_INPUT};;
					"SSH key") selectKey "${key}" && key=${_INPUT};;
					"DNS TTL") ask "DNS TTL" "Seconds, for example 300:" "${ttl}" && ttl=${_INPUT};;
					Region|Type|Image)
						if [ -z "${token}" ]; then note="Enter the API token first"
						elif [ "${names[cur]}" = Region ]; then selectRegion
						elif [ "${names[cur]}" = Image ]; then selectImage
						elif api GET "/linode/types?page_size=500"; then
							cp "${_WORK}/body" "${_WORK}/types"
							selectType
						else note=${_ERR}; fi;;
					Save)
						if ! [[ "${name}" =~ ^[A-Za-z0-9][A-Za-z0-9\ _.-]*$ ]]; then note="Enter a name using letters, numbers, spaces, - _ ."
						elif environmentExists "${name}" "${edit}"; then note="${_ERR}"
						elif [ -z "${token}" ]; then note="Enter the API token"
						elif [ -n "${ttl}" ] && ! [[ "${ttl}" =~ ^[0-9]+$ ]]; then note="DNS TTL must be a number"
						elif [[ "${user}${key}" == *\"* ]]; then note="Username and SSH key cannot contain quotes"
						elif [ -n "${bad}" ] && ! confirm "Save anyway?" "The token check failed:"$'\n'"${bad}" "${_WARN}"; then :
						elif "${save[@]}" "${name}" "${token}" "${user}" "${key}" "${ttl}" "${_REGION}" "${_TYPE}" "${_IMAGE}"; then
							_NEWENV=${name}; _TOKEN=${oldtoken}
							return 0
						else note="Could not write ${_ENV_FILE}"; fi;;
				esac
				drawMain;;
		esac
	done
}

#Changes an environment in .env, and reloads it when it is the open one
editEnvironment(){
	listEnvironments
	_PI=("${_ENVIRONMENTS[@]}"); _PT=("${_ENVIRONMENTS[@]}")
	_PICK=${_PI[0]}
	if [ ${#_PI[@]} -gt 1 ]; then
		pick "Edit environment" "${_ENVIRONMENT}" || return
		drawMain
	fi
	if [ "${_PICK}" = "${_ENVIRONMENT}" ]; then
		setupEnvironment "${_PICK}" || return
		_ENVIRONMENT="" #Forces a reload
		selectEnvironment "${_NEWENV}"
		[[ "${_MSG}" == *✗* ]] || say ok "Saved ${_NEWENV}"
	else
		setupEnvironment "${_PICK}" && say ok "Saved ${_NEWENV}"
	fi
}

#environmentExists NAME [EXCEPT]. Names that only differ in case or punctuation
#would share their settings.
environmentExists(){
	local name want
	envPrefix "$1"; want=${_PREFIX}
	listEnvironments
	for name in "${_ENVIRONMENTS[@]}"; do
		[ -n "$2" ] && [ "${name}" = "$2" ] && continue
		envPrefix "${name}"
		[ "${_PREFIX}" = "${want}" ] && { _ERR="Environment ${name} already exists"; return 0; }
	done
	return 1
}

#runBatch start|stop|terminate sel|all
runBatch(){
	local action=$1 scope=$2 want i id status names="" count=0 skipped=0 body title color=${_ACC} verb path why
	local -a targets
	want=${_SEL:-${_CURID}}
	if [ "${scope}" = sel ] && [ -z "${want}" ]; then
		say info "No instance selected"
		return
	fi
	#Always decide on fresh data
	loadInstances || return

	for ((i = 0; i < ${#_I_ID[@]}; i++)); do
		id=${_I_ID[i]}; status=${_I_STATUS[i]}
		if [ "${scope}" = sel ]; then
			case " ${want} " in *" ${id} "*) ;; *) continue;; esac
		fi
		case "${action}" in
			terminate) isProtected "${id}" && { skipped=$((skipped + 1)); continue; };;
			start) [ "${status}" = running ] && { skipped=$((skipped + 1)); continue; };;
			stop) [ "${status}" = offline ] && { skipped=$((skipped + 1)); continue; };;
		esac
		targets+=("${i}")
		count=$((count + 1))
		[ ${count} -le 8 ] && names+=$'\n'"  ${_I_LABEL[i]}  ${_I_IP4[i]}"
	done
	case "${action}" in
		terminate) verb="Terminate"; why="protected"; color=${_BAD};;
		start) verb="Start"; why="already running";;
		stop) verb="Stop"; why="already offline"; color=${_WARN};;
	esac
	if [ ${count} -eq 0 ]; then
		say info "Nothing to ${action} (${skipped} ${why})"
		return
	fi
	[ ${count} -gt 8 ] && names+=$'\n'"  … and $((count - 8)) more"

	title="${verb} ${count} instance(s) in ${_ENVIRONMENT}?"
	body="This affects:${names}"
	[ ${skipped} -gt 0 ] && body+=$'\n\n'"Skipping ${skipped} (${why})."
	[ "${action}" = terminate ] && body+=$'\n\n'"This permanently deletes them and cannot be undone."
	drawMain
	confirm "${title}" "${body}" "${color}" || { say info "Cancelled"; return; }
	if [ "${action}" = terminate ] && [ "${scope}" = all ]; then
		drawMain
		ask "Terminate ALL ${count} instances" "Type \"terminate\" to continue:" "" "${color}" || { say info "Cancelled"; return; }
		[ "${_INPUT}" = terminate ] || { say info "Cancelled: confirmation did not match"; return; }
	fi

	drawMain
	logStart "${verb} instances" ${count}
	if [ "${action}" = terminate ]; then
		loadDNS
	fi
	for i in "${targets[@]}"; do
		id=${_I_ID[i]}
		case "${action}" in
			terminate)
				if api DELETE "/linode/instances/${id}"; then
					report ok "Instance ${_I_LABEL[i]} deleted"
					deleteDNS "${_I_LABEL[i]}" "${_I_IP4[i]}"
				else
					report err "Instance ${_I_LABEL[i]} not deleted: ${_ERR}"
				fi;;
			*)
				path=boot; [ "${action}" = stop ] && path=shutdown
				if api POST "/linode/instances/${id}/${path}"; then
					report ok "Instance ${_I_LABEL[i]}: ${action} requested"
				else
					report err "Instance ${_I_LABEL[i]}: ${action} failed: ${_ERR}"
				fi;;
		esac
		_LOG_DONE=$((_LOG_DONE + 1))
	done
	logWait
	_SEL=""
	if loadInstances; then
		if [ ${_LOG_FAIL} -gt 0 ]; then say err "${verb}: ${_LOG_FAIL} problem(s)"; else say ok "${verb}: ${count} instance(s) done"; fi
	fi
}

viewInstance(){
	[ -z "${_CURID}" ] && return
	api GET "/linode/instances/${_CURID}" || { say err "${_ERR}"; return; }
	jq -r '
		"# Summary",
		"Status    " + .status,
		"ID        " + (.id | tostring),
		"Region    " + .region,
		"Type      " + (.type // "-"),
		"Image     " + (.image // "-"),
		"IPv4      " + (.ipv4 | join(", ")),
		"IPv6      " + (.ipv6 // "-"),
		"Specs     " + "\(.specs.vcpus) vCPU, \(.specs.memory) MB memory, \(.specs.disk) MB disk",
		"Created   " + .created,
		"Tags      " + ((.tags // []) | if length == 0 then "-" else join(", ") end),
		"", "# Full response"' "${_WORK}/body" > "${_WORK}/view"
	jq . "${_WORK}/body" >> "${_WORK}/view"
	pager "$(jq -r .label "${_WORK}/body")" "${_WORK}/view"
}

#sshTo IP [OPTIONS/COMMAND...] with the settings shared by the check and the session
sshTo(){
	local ip=$1
	shift
	ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no -o ConnectTimeout=4 -o LogLevel=ERROR -i "${_KEYNAME}" "$@" "root@${ip}"
}

#waitStep N STATE TEXT draws one step of the wait screen
waitStep(){
	local icon style=""
	case $2 in
		done) icon="✓"; style=${_OK};;
		busy) icon=${_SPINNER:$((_FRAME % 10)):1}; style=${_ACC};;
		*) icon="○"; style=${_DIM};;
	esac
	modalLine "$1" "${icon}  $3" "${style}"
}

#waitForSSH LABEL IP ID shows progress until the instance accepts SSH.
#Returns 1 when the user cancels. Checks run in the background so that the
#screen stays responsive.
waitForSSH(){
	local label=$1 ip=$2 id=$3 dir="${_WORK}/wait" status="" known=0 ready=0 stop=0
	local poll="" probe="" nextpoll=0 nextprobe=0 began=${SECONDS} now rc last="" boot text framed=0
	_SPINNER='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'; _FRAME=0
	mkdir -p "${dir}"
	drawMain
	trap 'stop=1' INT
	#Wake up ten times a second for the animation
	stty min 0 time 1
	while [ ${stop} -eq 0 ]; do
		now=$((SECONDS - began))

		#Instance status, until it is running
		if [ -n "${poll}" ]; then
			if ! kill -0 "${poll}" 2> /dev/null; then
				wait "${poll}" 2> /dev/null && status=$(cat "${dir}/status")
				poll=""; known=1; nextpoll=$((now + 4))
			fi
		elif [ "${status}" != running ] && [ ${now} -ge ${nextpoll} ]; then
			(
				_UI=0; _WORK=${dir}
				api GET "/linode/instances/${id}" && jq -r .status "${dir}/body" > "${dir}/status"
			) < /dev/null > /dev/null 2>&1 &
			poll=$!
		fi

		#SSH, as soon as the instance runs or when its status cannot be read
		if [ -n "${probe}" ]; then
			if ! kill -0 "${probe}" 2> /dev/null; then
				wait "${probe}" 2> /dev/null; rc=$?
				probe=""; nextprobe=$((now + 2))
				last=$(tail -1 "${dir}/ssh" | tr -d '\r')
				#A refused login still means that the server is up. The session
				#can then ask for a passphrase or password.
				case "${rc}:${last}" in
					0:*|*"Permission denied"*|*"Too many authentication failures"*) ready=1;;
				esac
			fi
		elif [ ${known} -eq 1 ] && [ ${now} -ge ${nextprobe} ]; then
			case "${status}" in
				running|"")
					sshTo "${ip}" -n -o BatchMode=yes -o RemoteCommand=true < /dev/null > /dev/null 2> "${dir}/ssh" &
					probe=$!;;
			esac
		fi

		#Only draw the frame when needed, redrawing it all the time would flicker
		if [ ${framed} -eq 0 ]; then
			modal 66 13 "Connecting to ${label}" "esc cancel"
			modalLine 1 "root@${ip}" "${_DIM}"
			put $((_MR + _MH - 2)) $((_MC + 3)) "${_BAR}${_BOLD}  Cancel  ${_R}"
			framed=1
		fi
		boot=busy; text="Instance is starting (${status:-checking})"
		case "${status}" in
			running) boot=done; text="Instance is running";;
			offline|stopped) text="Instance is ${status}";;
			"") [ ${known} -eq 1 ] && text="Instance status is not available";;
		esac
		waitStep 3 ${boot} "${text}"
		if [ ${ready} -eq 1 ]; then waitStep 4 done "SSH is ready"
		elif [ "${status}" = running ] || [ ${known} -eq 1 -a -z "${status}" ]; then waitStep 4 busy "Waiting for SSH to answer"
		else waitStep 4 todo "Waiting for SSH to answer"; fi
		printf -v text 'Elapsed %d:%02d' $((now / 60)) $((now % 60))
		modalLine 6 "${text}" "${_DIM}"
		if [ "${status}" = offline ]; then
			modalLine 8 "It is not running. Press esc, then s to start it." "${_WARN}"
		elif [ ${now} -ge 120 ]; then
			modalLine 8 "This takes longer than usual. Does the firewall allow port 22?" "${_WARN}"
			modalLine 9 "${last}" "${_DIM}"
		else
			modalLine 8 "A new instance usually needs about a minute." "${_DIM}"
		fi
		flush
		if [ ${ready} -eq 1 ]; then sleep 0.4; break; fi

		_FRAME=$((_FRAME + 1))
		readKey
		case "${_KEY}" in
			TICK) [ $((_FRAME % 10)) -eq 0 ] && backdrop && framed=0;;
			ESC|ENTER|q) stop=1;;
		esac
	done
	for rc in ${poll} ${probe}; do
		kill "${rc}" 2> /dev/null
		wait "${rc}" 2> /dev/null
	done
	stty min 0 time 10
	trap 'exit 130' INT
	[ ${ready} -eq 1 ]
}

#connectInstance LABEL IP ID waits for SSH, opens a session in the normal
#terminal screen and returns to the TUI afterwards
connectInstance(){
	local label=$1 ip=$2 rc text
	if ! checkSSH; then
		say err "SSH key not found (${_KEYNAME:-not set})"
		return
	fi
	if ! waitForSSH "$@"; then
		say info "Stopped waiting for ${label}. Press o to try again."
		loadInstances
		return
	fi
	uiSuspend
	#Start on an empty screen without wiping what was there
	printf '\033[%s;1H' "${_ROWS}"
	printf '%s' "${_SP:0:${_ROWS}}" | tr ' ' '\n'
	printf '\033[H'
	pad "  Connected to ${label} (${ip})   Type exit to return" "${_COLS}"
	printf '%s%s%s\n\n' "${_PILL}" "${_P}" "${_R}"
	trap ':' INT
	#Prompts and the session use the terminal itself, only ssh's own errors go here
	sshTo "${ip}" 2> "${_WORK}/ssh"
	rc=$?
	trap 'exit 130' INT
	uiResume
	drawMain
	loadInstances
	#255 is a connection problem, anything else is the exit code of the session
	if [ ${rc} -eq 255 ]; then
		text=$(tail -1 "${_WORK}/ssh" | tr -d '\r')
		say err "SSH to ${label}: ${text:-connection lost}"
	else
		say ok "SSH session with ${label} ended"
	fi
}

connectSelected(){
	[ -z "${_CURID}" ] && return
	local i=${_VIS[_CUR]}
	connectInstance "${_I_LABEL[i]}" "${_I_IP4[i]}" "${_I_ID[i]}"
}

## SOCKS proxies are ssh processes in the background. Each one listens on a
## control socket, ${_WORK}/s<port>, that disappears when the connection ends.

#stopProxy INDEX closes a proxy and forgets it
stopProxy(){
	local i
	local -a ports ids labels
	ssh -S "${_WORK}/s${_PX_PORT[$1]}" -O exit proxy > /dev/null 2>&1
	for ((i = 0; i < ${#_PX_PORT[@]}; i++)); do
		[ ${i} -eq "$1" ] && continue
		ports+=("${_PX_PORT[i]}"); ids+=("${_PX_ID[i]}"); labels+=("${_PX_LABEL[i]}")
	done
	_PX_PORT=("${ports[@]}"); _PX_ID=("${ids[@]}"); _PX_LABEL=("${labels[@]}")
}

stopProxies(){
	while [ ${#_PX_PORT[@]} -gt 0 ]; do stopProxy 0; done
}

#Forgets proxies whose connection was lost. Returns 0 when there were any.
checkProxies(){
	local i lost=1
	for ((i = ${#_PX_PORT[@]} - 1; i >= 0; i--)); do
		[ -S "${_WORK}/s${_PX_PORT[i]}" ] && continue
		say err "SOCKS proxy to ${_PX_LABEL[i]} on port ${_PX_PORT[i]} was disconnected"
		stopProxy ${i}
		lost=0
	done
	return ${lost}
}

#openProxy IP PORT [SSH OPTIONS...] returns once the proxy accepts connections.
#Errors land in ${_WORK}/ssh.
openProxy(){
	local ip=$1 port=$2
	shift 2
	sshTo "${ip}" -f -N -M -S "${_WORK}/s${port}" -D "127.0.0.1:${port}" -o ControlPersist=no -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 "$@" > /dev/null 2> "${_WORK}/ssh"
}

#Starts a SOCKS proxy through the highlighted instance, or stops the one it has
toggleProxy(){
	local i id label ip port rc text
	if [ -z "${_CURID}" ]; then say info "No instance selected"; return; fi
	i=${_VIS[_CUR]}
	id=${_I_ID[i]}; label=${_I_LABEL[i]}; ip=${_I_IP4[i]}
	checkProxies
	for ((i = 0; i < ${#_PX_PORT[@]}; i++)); do
		[ "${_PX_ID[i]}" = "${id}" ] || continue
		port=${_PX_PORT[i]}
		confirm "Stop SOCKS proxy?" "The proxy to ${label} is running on localhost:${port}." "${_WARN}" || return
		stopProxy ${i}
		say ok "SOCKS proxy to ${label} stopped"
		return
	done
	if [ "${_I_STATUS[${_VIS[_CUR]}]}" != running ]; then
		say err "${label} is not running. Press s to start it."
		return
	fi
	if ! checkSSH; then
		say err "SSH key not found (${_KEYNAME:-not set})"
		return
	fi
	port=1080; text="Local port:"
	while true; do
		drawMain
		ask "SOCKS proxy through ${label}" "${text}" "${port}" || { say info "Cancelled"; return; }
		port=${_INPUT}
		if ! [[ "${port}" =~ ^[1-9][0-9]{0,4}$ ]] || [ "${port}" -gt 65535 ]; then
			text="Enter a number from 1 to 65535:"
		elif (exec 3<> "/dev/tcp/127.0.0.1/${port}") 2> /dev/null; then
			text="Port ${port} is already in use. Choose another one:"
		else
			break
		fi
	done
	say info "Connecting to ${label}…"
	drawMain
	openProxy "${ip}" "${port}" -o BatchMode=yes < /dev/null; rc=$?
	if [ ${rc} -ne 0 ] && grep -q "Permission denied" "${_WORK}/ssh"; then
		#The key may need a passphrase, which ssh asks for in the normal screen
		uiSuspend
		printf '\nSOCKS proxy through %s (%s)\n' "${label}" "${ip}"
		trap ':' INT
		openProxy "${ip}" "${port}"; rc=$?
		trap 'exit 130' INT
		uiResume
	fi
	if [ ${rc} -ne 0 ]; then
		text=$(tail -1 "${_WORK}/ssh" | tr -d '\r')
		say err "SOCKS proxy to ${label}: ${text:-connection failed}"
		return
	fi
	_PX_PORT+=("${port}"); _PX_ID+=("${id}"); _PX_LABEL+=("${label}")
	say ok "SOCKS proxy to ${label} is running on localhost:${port}. Press k to stop it."
}

createInventory(){
	local file i
	ask "Create Ansible inventory" "File name (saved in tmp/):" "inventory" || return
	case "${_INPUT}" in
		''|.|..|*/*) say err "Invalid file name"; return;;
	esac
	loadInstances || return
	mkdir -p "${_SCRIPTDIR}/tmp"
	file="${_SCRIPTDIR}/tmp/${_INPUT}"
	if [ -e "${file}" ]; then
		drawMain
		confirm "Overwrite file?" "tmp/${_INPUT} already exists." "${_WARN}" || return
	fi
	if {
		printf '[all:vars]\nansible_ssh_common_args=-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null\nansible_user=root\nansible_ssh_private_key_file=%s\n\n[nodes]\n' "${_KEYNAME}"
		for ((i = 0; i < ${#_I_ID[@]}; i++)); do
			printf '%s\tansible_host=%s\n' "${_I_LABEL[i]}" "${_I_IP4[i]}"
		done
	} > "${file}"; then
		say ok "Inventory file created: ${file}"
	else
		say err "Could not write ${file}"
	fi
}

selectRegion(){
	api GET "/regions?page_size=500" || { say err "${_ERR}"; return 1; }
	loadItems '.data | sort_by(.id)[] | [.id, ((.id + "                  ")[0:18] + (.label // .country))]'
	pick "Region" "${_REGION}" && _REGION=${_PICK}
}

selectType(){
	loadItems '.data[] | [.id, ((.label + (" " * 28))[0:28] + ((.vcpus | tostring) + " vCPU" + (" " * 9))[0:10] + ((.memory / 1024 | floor | tostring) + " GB" + (" " * 8))[0:9] + ((.disk / 1024 | floor | tostring) + " GB disk" + (" " * 8))[0:15] + "$" + (.price.hourly | tostring) + "/hr")]' "${_WORK}/types"
	pick "Type" "${_TYPE}" && _TYPE=${_PICK}
}

selectImage(){
	api GET "/images?page_size=500" || { say err "${_ERR}"; return 1; }
	loadItems '.data | sort_by(.id)[] | [.id, ((.id + (" " * 30))[0:([30, (.id | length) + 2] | max)] + .label)]'
	pick "Image" "${_IMAGE}" && _IMAGE=${_PICK}
}

selectFirewall(){
	api GET "/networking/firewalls?page_size=500" || { say err "${_ERR}"; return 1; }
	loadItems '.data[] | [.id, .label]'
	_PI+=("none"); _PT+=("No firewall")
	pick "Firewall" "${_FIREWALL:-none}" || return 1
	local i
	_FIREWALL=${_PICK}
	for ((i = 0; i < ${#_PI[@]}; i++)); do
		[ "${_PI[i]}" = "${_PICK}" ] && _FIREWALL_NAME=${_PT[i]}
	done
	[ "${_FIREWALL}" = none ] && _FIREWALL=""
}

#Choosing a domain turns DNS records on
selectDomain(){
	local i
	api GET "/domains?page_size=500" || { say err "${_ERR}"; return 1; }
	loadItems '.data | map(select(.type == "master")) | sort_by(.domain)[] | [.id, .domain]'
	if [ ${#_PI[@]} -eq 0 ]; then
		say err "This Linode account has no domains"
		return 1
	fi
	_PI=("none" "${_PI[@]}"); _PT=("No DNS records" "${_PT[@]}")
	#Start on the first domain, the row was opened to create records
	pick "Create DNS records in" "${_DOMAINID:-${_PI[1]}}" || return 1
	_UPDATE_DNS=0; _DOMAINID=""; _DOMAIN=""
	[ "${_PICK}" = none ] && return
	_UPDATE_DNS=1; _DOMAINID=${_PICK}
	for ((i = 1; i < ${#_PI[@]}; i++)); do
		[ "${_PI[i]}" = "${_PICK}" ] && _DOMAIN=${_PT[i]}
	done
}

#Saves this account's StackScripts in ${_WORK}/scripts, there are thousands of
#public ones
loadStackScripts(){
	api GET "/linode/stackscripts?page_size=500" "" '{"mine": true}' && cp "${_WORK}/body" "${_WORK}/scripts"
}

#Fills _PI/_PT from ${_WORK}/scripts
listStackScripts(){
	loadItems '.data | sort_by(.label)[] | [.id, ((.label + (" " * 30))[0:([30, (.label | length) + 2] | max)] + "ID " + (.id | tostring))]' "${_WORK}/scripts"
}

#Offers the StackScripts in ${_WORK}/scripts and asks for the fields they need
selectStackScript(){
	local field label choices data="{}"
	listStackScripts
	_PI=("none" "${_PI[@]}"); _PT=("No StackScript" "${_PT[@]}")
	pick "StackScript" "${_STACKSCRIPTID:-none}" || return 1
	if [ "${_PICK}" = none ]; then
		clearStackScript "No StackScript"
		return
	fi
	jq --arg id "${_PICK}" '.data[] | select((.id | tostring) == $id)' "${_WORK}/scripts" > "${_WORK}/script"
	#Only replace the current choice once every field is answered
	while IFS= read -r field <&3; do
		[ -z "${field}" ] && continue
		label=$(jq -r --arg f "${field}" '.user_defined_fields[] | select(.name == $f) | .label // .name' "${_WORK}/script")
		choices=$(jq -r --arg f "${field}" '.user_defined_fields[] | select(.name == $f) | .oneof // ""' "${_WORK}/script")
		if [ -n "${choices}" ]; then
			IFS=, read -r -a _PI <<< "${choices}"
			_PT=("${_PI[@]}")
			pick "${label}" "" || return 1
			_INPUT=${_PICK}
		else
			choices=$(jq -r --arg f "${field}" '.user_defined_fields[] | select(.name == $f) | .manyof // .example // ""' "${_WORK}/script")
			ask "StackScript: ${field}" "${label}${choices:+ (e.g. ${choices})}" "" || return 1
		fi
		data=$(_DATA=${data} _V=${_INPUT} jq -nc --arg f "${field}" '(env._DATA | fromjson) + {($f): env._V}')
	done 3< <(jq -r '.user_defined_fields[]? | select((.name | ascii_downcase) != "hostname" and .default == null) | .name' "${_WORK}/script")
	useStackScript "${_WORK}/script"
	_SCRIPT_DATA=${data}
}

#Sets _ERR and returns 1 when the form is incomplete
validateCreate(){
	_ERR=""
	if [ -z "${_REGION}" ]; then _ERR="Choose a region"
	elif [ -z "${_TYPE}" ]; then _ERR="Choose a type"
	elif [ -z "${_IMAGE}" ]; then _ERR="Choose an image"
	elif ! [[ "${_LABEL}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then _ERR="Enter a name using letters, numbers, - _ ."
	elif ! [[ "${_REPLICAS}" =~ ^[1-9][0-9]{0,2}$ ]]; then _ERR="Count must be a number from 1 to 999"
	fi
	[ -z "${_ERR}" ]
}

createInstance(){
	local cur=0 i n note="" cost dns body
	local -a names values
	api GET "/linode/types?page_size=500" || { say err "${_ERR}"; return; }
	cp "${_WORK}/body" "${_WORK}/types"
	_REGION=${_DEFAULT_REGION}; _TYPE=${_DEFAULT_TYPE}; _IMAGE=${_DEFAULT_IMAGE}
	_FIREWALL=""; _FIREWALL_NAME="No firewall"; _LABEL=""; _REPLICAS=1; _UPDATE_DNS=0
	_DOMAIN=""; _DOMAINID=""
	names=("Region" "Type" "Image" "Firewall")
	clearStackScript "No StackScript"
	if ! loadStackScripts; then
		note="StackScripts not loaded: ${_ERR}"
	elif [ "$(jq '.data | length' "${_WORK}/scripts")" -gt 0 ]; then
		names+=("StackScript")
	fi
	names+=("Name" "Count" "DNS records")
	n=${#names[@]}
	while true; do
		dns="no"
		[ ${_UPDATE_DNS} -eq 1 ] && dns="yes, in ${_DOMAIN}"
		values=("${_REGION}" "${_TYPE}" "${_IMAGE}" "${_FIREWALL_NAME}")
		[ "${names[4]}" = StackScript ] && values+=("${_SCRIPT_NAME}")
		values+=("${_LABEL}" "${_REPLICAS}" "${dns}")
		cost=$(jq -r --arg t "${_TYPE}" --arg n "${_REPLICAS}" '.data[] | select(.id == $t) | (.price.hourly * ($n | tonumber? // 0) * 10000 | round / 10000 | tostring)' "${_WORK}/types")
		modal 72 $((n + 8)) "Create instances" "↑↓ move · enter edit · esc cancel"
		for ((i = 0; i < n; i++)); do
			pad "${names[i]}" 14
			body="${_P}${values[i]:-choose…}"
			if [ ${i} -eq ${cur} ]; then modalLine $((i + 2)) "› ${body}" "${_BAR}"; else modalLine $((i + 2)) "  ${body}"; fi
		done
		if [ ${cur} -eq ${n} ]; then modalLine $((n + 3)) "› Create" "${_BAR}${_BOLD}"; else modalLine $((n + 3)) "  Create" "${_ACC}${_BOLD}"; fi
		if [ -n "${note}" ]; then modalLine $((n + 5)) "${note}" "${_BAD}"
		elif [ -n "${cost}" ]; then modalLine $((n + 5)) "Estimated cost: \$${cost}/hr (base price)" "${_DIM}"; fi
		flush
		readKey
		[ "${_KEY}" != TICK ] && note=""
		case "${_KEY}" in
			TICK) backdrop;;
			UP) [ ${cur} -gt 0 ] && cur=$((cur - 1));;
			DOWN|TAB) [ ${cur} -lt ${n} ] && cur=$((cur + 1));;
			ESC) say info "Cancelled"; return;;
			ENTER|' ')
				_MSG=""; _MSGTEXT=""
				case "${names[cur]:-Create}" in
					Region) selectRegion;;
					Type) selectType;;
					Image) selectImage;;
					Firewall) selectFirewall;;
					StackScript) selectStackScript;;
					Name) ask "Name" "Instances are named NAME-1, NAME-2, …" "${_LABEL}" && _LABEL=${_INPUT};;
					Count) ask "Count" "How many instances?" "${_REPLICAS}" && _REPLICAS=${_INPUT};;
					"DNS records") selectDomain;;
					Create)
						if validateCreate; then
							drawMain
							body="${_REPLICAS} × ${_TYPE} in ${_REGION}"$'\n'"Image     ${_IMAGE}"$'\n'"Firewall  ${_FIREWALL_NAME}"$'\n'"Script    ${_SCRIPT_NAME}"$'\n'"Names     ${_LABEL}-1"
							[ "${_REPLICAS}" -gt 1 ] && body+=" to ${_LABEL}-${_REPLICAS}"
							body+=$'\n'"DNS       ${dns}"$'\n'"Cost      \$${cost:-?}/hr (base price)"
							confirm "Create in ${_ENVIRONMENT}?" "${body}" && break
						else
							note=${_ERR}
						fi;;
				esac
				#Failed lookups leave their message in the status line
				drawMain;;
		esac
	done

	generatePassword
	drawMain
	logStart "Creating instances" "${_REPLICAS}"
	report info "Root password: ${_PASSWORD}"
	report info "Save it now, it is not stored anywhere."
	createInstances
	logWait
	_PASSWORD=""
	if [ ${_LOG_FAIL} -gt 0 ]; then say err "Create: ${_LOG_FAIL} problem(s)"; else say ok "${_REPLICAS} instance(s) created"; fi
	local ip=${_IP} id=${_ID}
	loadInstances
	drawMain
	if [ "${_REPLICAS}" -eq 1 ] && [ -n "${ip}" ]; then
		confirm "Connect now?" "Open an SSH session to ${_LABEL}-1 (${ip})"$'\n'"as soon as it is ready?" && connectInstance "${_LABEL}-1" "${ip}" "${id}"
	fi
}

#pickStackScript TITLE [PRESELECTED_ID] loads this account's StackScripts and asks
#for one. The chosen one lands in ${_WORK}/script.
pickStackScript(){
	loadStackScripts || { say err "StackScripts not loaded: ${_ERR}"; return 1; }
	listStackScripts
	if [ ${#_PI[@]} -eq 0 ]; then
		say info "No StackScripts in ${_ENVIRONMENT}"
		return 1
	fi
	drawMain
	pick "$1" "$2" || return 1
	jq --arg id "${_PICK}" '.data[] | select((.id | tostring) == $id)' "${_WORK}/scripts" > "${_WORK}/script"
}

#Shows StackScripts until the list is closed
viewStackScripts(){
	local id="" line n w
	while pickStackScript "View StackScript" "${id}"; do
		id=${_PICK}
		jq -r '
			"# Summary",
			"ID           " + (.id | tostring),
			"Description  " + (.description // "" | if . == "" then "-" else gsub("[[:cntrl:]]"; " ") end),
			"Visibility   " + (if .is_public then "public" else "private" end),
			"Images       " + (.images | join(", ")),
			"Deployments  " + "\(.deployments_active) active, \(.deployments_total) total",
			"Created      " + .created,
			"Updated      " + .updated,
			"", "# Fields",
			(if (.user_defined_fields // []) == [] then "-" else .user_defined_fields[]
				| .name + "  " + (.label // "") + (if .default == null then "" else " (default: \(.default))" end) end),
			"", "# Script"' "${_WORK}/script" > "${_WORK}/view"
		#Line numbers also keep comments from being shown as headings. Long lines
		#continue on the next one.
		w=$((_COLS - 4)); [ ${w} -gt 100 ] && w=100
		w=$((w - 10)); n=0
		jq -r '.script' "${_WORK}/script" | LC_ALL=C tr -d '\000-\010\013-\037\177' | expand -t 4 | while IFS= read -r line; do
			n=$((n + 1))
			printf '%4d  %s\n' ${n} "${line:0:${w}}"
			while [ ${#line} -gt ${w} ]; do
				line=${line:${w}}
				printf '      %s\n' "${line:0:${w}}"
			done
		done >> "${_WORK}/view"
		drawMain
		pager "$(jq -r .label "${_WORK}/script")" "${_WORK}/view"
		drawMain
	done
}

#Offers the shell scripts in the script directory, or a path to type -> _INPUT
selectScriptFile(){
	local file
	_PI=(); _PT=()
	for file in *.sh; do
		[ -f "${file}" ] && [ "${file}" != "${0##*/}" ] && { _PI+=("${file}"); _PT+=("${file}"); }
	done
	_PI+=("type"); _PT+=("Type a path…")
	pick "Upload which script?" "" || return 1
	_INPUT=${_PICK}
	[ "${_PICK}" = type ] || return 0
	_INPUT=""
	while true; do
		drawMain
		ask "Script file" "Path, relative paths start in the script directory:" "${_INPUT}" || return 1
		_INPUT=${_INPUT/#\~\//${HOME}/}
		[ -f "${_INPUT}" ] && [ -r "${_INPUT}" ] && return 0
		say err "Cannot read ${_INPUT:-an empty path}"
	done
}

#Asks which images a new StackScript can be used with -> ${_WORK}/images (JSON)
selectScriptImages(){
	_PI=(all debian one)
	_PT=("Any image" "Ubuntu and Debian images" "One image…")
	pick "Which images can use it?" "" || return 1
	case "${_PICK}" in
		all) echo '["any/all"]' > "${_WORK}/images"; _INPUT="any"; return;;
	esac
	local choice=${_PICK}
	api GET "/images?page_size=500" || { say err "${_ERR}"; return 1; }
	#StackScripts only accept the images that Linode provides
	if [ "${choice}" = debian ]; then
		jq -c '[.data[] | select(.is_public and (.deprecated | not) and (.id | test("^linode/(ubuntu|debian)[0-9.]+$"))) | .id]' "${_WORK}/body" > "${_WORK}/images"
		_INPUT="Ubuntu and Debian"
	else
		loadItems '.data | map(select(.is_public)) | sort_by(.id)[] | [.id, ((.id + (" " * 30))[0:([30, (.id | length) + 2] | max)] + .label)]'
		drawMain
		pick "Image" "${_DEFAULT_IMAGE}" || return 1
		jq -nc --arg i "${_PICK}" '[$i]' > "${_WORK}/images"
		_INPUT=${_PICK}
	fi
}

#Uploads a local file as a new private StackScript, or as the new content of an
#existing one with the same name
uploadStackScript(){
	local file label id="" images body
	selectScriptFile || return
	file=${_INPUT}
	if [ ! -s "${file}" ]; then say err "${file} is empty"; return; fi
	label=${file##*/}
	drawMain
	ask "StackScript name" "Name in Linode:" "${label%.sh}" || return
	label=${_INPUT}
	if [ -z "${label}" ]; then say err "A StackScript needs a name"; return; fi

	loadStackScripts || { say err "StackScripts not loaded: ${_ERR}"; return; }
	loadItems ".data | map(select(.label == $(jq -nc --arg l "${label}" '$l')))[]"' | [.id, "Replace the script in ID \(.id), updated \(.updated)"]' "${_WORK}/scripts"
	if [ ${#_PI[@]} -gt 0 ]; then
		_PI+=("new"); _PT+=("Add another StackScript with the same name")
		drawMain
		pick "${label} already exists" "" || return
		[ "${_PICK}" = new ] || id=${_PICK}
	fi
	drawMain
	if [ -n "${id}" ]; then
		body="File      ${file}"$'\n'"Replaces  ${label} (ID ${id})"$'\n\n'"The current content is overwritten. Its other settings"$'\n'"and existing instances do not change."
		confirm "Replace StackScript in ${_ENVIRONMENT}?" "${body}" "${_WARN}" || { say info "Cancelled"; return; }
		jq -Rs '{script: .}' < "${file}" > "${_WORK}/request"
		set -- PUT "/linode/stackscripts/${id}"
	else
		selectScriptImages || return
		images=${_INPUT}
		drawMain
		body="File        ${file}"$'\n'"Name        ${label}"$'\n'"Images      ${images}"$'\n'"Visibility  private"
		confirm "Upload to ${_ENVIRONMENT}?" "${body}" || { say info "Cancelled"; return; }
		jq -Rs --arg l "${label}" --argjson i "$(cat "${_WORK}/images")" '{label: $l, images: $i, is_public: false, script: .}' < "${file}" > "${_WORK}/request"
		set -- POST "/linode/stackscripts"
	fi
	if api "$1" "$2" "${_WORK}/request"; then
		id=$(jq -r .id "${_WORK}/body")
		say ok "StackScript ${label} uploaded (ID ${id})"
	else
		say err "Upload failed: ${_ERR}"
	fi
	rm -f "${_WORK}/request"
}

deleteStackScript(){
	local id label
	pickStackScript "Delete StackScript" || return
	id=${_PICK}; label=$(jq -r '.label | gsub("[[:cntrl:]]"; " ")' "${_WORK}/script")
	drawMain
	confirm "Delete StackScript in ${_ENVIRONMENT}?" "${label}  ID ${id}"$'\n\n'"This permanently deletes it and cannot be undone."$'\n'"Existing instances are not affected." "${_BAD}" || { say info "Cancelled"; return; }
	if api DELETE "/linode/stackscripts/${id}"; then
		say ok "StackScript ${label} deleted"
	else
		say err "StackScript ${label} not deleted: ${_ERR}"
	fi
}

#Submenu, stays open until esc
stackScriptMenu(){
	local last=view
	while true; do
		_PI=(view upload delete)
		_PT=("View StackScripts" "Upload a StackScript" "Delete a StackScript")
		pick "StackScripts" "${last}" || return
		last=${_PICK}
		_MSG=""; _MSGTEXT=""
		drawMain
		case "${last}" in
			view) viewStackScripts;;
			upload) uploadStackScript;;
			delete) deleteStackScript;;
		esac
		drawMain
	done
}

showHelp(){
	cat > "${_WORK}/help" <<-'EOF'
	# Navigate
	↑ ↓              Move
	PgUp PgDn g G    Page up, page down, first, last
	/                Filter by name, ID, address, status, region or type
	esc              Clear the filter, then the selection
	space            Select or unselect an instance
	*                Select everything listed, or nothing

	# Act on the selection, or the highlighted instance if none is selected
	s                Start
	x                Stop
	d                Terminate

	# Act on the highlighted instance
	enter            View details
	o                Connect using SSH
	k                Start a SOCKS proxy on a local port, or stop it. Proxies
	                 keep running in the background until you quit

	# Act on the whole environment, ignoring filter and selection
	S                Start all
	X                Stop all
	D                Terminate all

	# Other
	c                Create instances
	i                Create an Ansible inventory
	t                View, upload and delete StackScripts
	e                Switch environment
	n                Add an environment to .env
	E                Edit an environment in .env
	r                Refresh
	a                Show all actions as a menu
	q                Quit

	◆ marks instances listed in .protected. They are never terminated.
	EOF
	pager "Help" "${_WORK}/help"
}

actionMenu(){
	_PI=(c d ENTER o k s S x X D i t e n E r)
	_PT=("Create instances" "Terminate instance(s)" "View instance" "Connect to instance" "Start or stop SOCKS proxy" "Start instance(s)" "Start all instances" "Stop instance(s)" "Stop all instances" "Terminate all instances" "Create Ansible inventory" "StackScripts…" "Switch environment" "Add environment" "Edit environment" "Refresh")
	pick "Actions" "" || return
	drawMain
	handleKey "${_PICK}"
}

handleKey(){
	local i all
	case "$1" in
		UP) [ "${_CUR}" -gt 0 ] && _CUR=$((_CUR - 1));;
		DOWN) _CUR=$((_CUR + 1));; #drawMain keeps it in range
		PGUP) _CUR=$((_CUR - _VIEW));;
		PGDN) _CUR=$((_CUR + _VIEW));;
		HOME|g) _CUR=0;;
		END|G) _CUR=${#_VIS[@]};;
		' ') [ -n "${_CURID}" ] && { toggleSelected "${_CURID}"; _CUR=$((_CUR + 1)); };;
		'*')
			all=1
			for i in "${_VIS[@]}"; do isSelected "${_I_ID[i]}" || all=0; done
			if [ ${all} -eq 1 ]; then _SEL=""; else
				for i in "${_VIS[@]}"; do isSelected "${_I_ID[i]}" || toggleSelected "${_I_ID[i]}"; done
			fi;;
		/) ask "Filter" "Show instances containing:" "${_FILTER}" && { _FILTER=${_INPUT}; applyFilter; };;
		ESC) if [ -n "${_FILTER}" ]; then _FILTER=""; applyFilter; else _SEL=""; fi;;
		ENTER) viewInstance;;
		a) actionMenu;;
		c) createInstance;;
		s) runBatch start sel;;
		S) runBatch start all;;
		x) runBatch stop sel;;
		X) runBatch stop all;;
		d) runBatch terminate sel;;
		D) runBatch terminate all;;
		o) connectSelected;;
		k) toggleProxy;;
		i) createInventory;;
		t) stackScriptMenu;;
		e) selectEnvironment;;
		n) setupEnvironment && selectEnvironment "${_NEWENV}";;
		E) editEnvironment;;
		r) loadInstances && say ok "Refreshed";;
		\?) showHelp;;
		q) exit 0;;
	esac
}

mainLoop(){
	while true; do
		drawMain
		while true; do
			readKey
			[ "${_KEY}" != TICK ] && break
			if uiSize; then printf '\033[2J'; break; fi
			checkProxies && break
			#Follow instances that are booting, shutting down and so on
			if [ "${_BUSY}" = 1 ] && [ $((SECONDS - _LOADED)) -ge 5 ]; then
				_LOADED=${SECONDS}
				loadInstances
				break
			fi
		done
		[ "${_KEY}" != TICK ] && handleKey "${_KEY}"
	done
}

## Bulk mode, no TUI
createInstanceBulk(){
	if [ $# -lt 6 ]; then
		usage
		exit 1
	fi
	checkEnvFile
	if ! loadEnvironment "$1"; then
		echo "${_ERR}. Exiting..."
		exit 1
	fi
	_REGION=$2; _TYPE=$3; _IMAGE=$4; _LABEL=$5; _REPLICAS=$6; _PASSWORD=$7
	_FIREWALL=""; _LOG_FAIL=0; _LOG_DONE=0
	if ! [[ "${_REPLICAS}" =~ ^[1-9][0-9]*$ ]]; then
		echo "REPLICAS must be a number. Exiting..."
		exit 1
	fi
	[ -z "${_PASSWORD}" ] && generatePassword
	clearStackScript "No StackScript"
	if [ -n "$8" ]; then
		if ! api GET "/linode/stackscripts/$8"; then
			echo "StackScript $8: ${_ERR}. Exiting..."
			exit 1
		fi
		useStackScript "${_WORK}/body"
		if [ -n "${_SCRIPT_FIELDS}" ]; then
			echo "StackScript $8 needs values for: ${_SCRIPT_FIELDS//$'\n'/, }. Use the interactive mode. Exiting..."
			exit 1
		fi
	fi
	_UPDATE_DNS=0
	if [ -n "$9" ]; then
		if ! findDomain "$9"; then
			echo "${_ERR}. Nothing was created. Exiting..."
			exit 1
		fi
		_UPDATE_DNS=1
	fi
	printf '\nThe root password is: %s\n' "${_PASSWORD}"
	createInstances
	if [ "${_REPLICAS}" -gt 1 ]; then
		sleep 1
		printf '\nID,Label,IPv4,IPv6,Status\n'
		if api GET "/linode/instances?page_size=500"; then
			jq -r '.data[] | (.id|tostring) + "," + .label + "," + .ipv4[0] + "," + .ipv6 + "," + .status' "${_WORK}/body"
		else
			echo "${_ERR}" >&2
		fi
	fi
	[ ${_LOG_FAIL} -eq 0 ]
}

usage(){
	echo "Usage:   ./run.sh  (interactive)"
	echo "Bulk:    ./run.sh ENVIRONMENT REGION TYPE IMAGE LABEL REPLICAS [PASSWORD] [STACKSCRIPT_ID] [DOMAIN]"
	echo "Example: ./run.sh personal us-ord g6-standard-1 linode/ubuntu22.04 lab 10 PaSs312!"
	echo "Give \"\" for a random PASSWORD or no STACKSCRIPT_ID when setting a later value."
}

##Execute
case "$1" in
	help|-h|--help) usage; exit;;
esac

checkApps
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
_WORK=$(mktemp -d "${TMPDIR:-/tmp}/linode.XXXXXX") || exit 1

if [ $# -gt 0 ]; then
	createInstanceBulk "$@"
	exit
fi

if [ ! -t 0 ] || [ ! -t 1 ]; then
	echo "The interactive mode needs a terminal. Exiting..."
	exit 1
fi

setupLocale
setupStyle
_F=""; _SEL=""; _FILTER=""; _CURID=""; _CUR=0; _TOP=0; _VIEW=1; _BUSY=0; _MSG=""; _MSGTEXT=""; _LOADED=""
_TILDE="~" #Kept in a variable, bash versions disagree on ~ in replacements
_I_ID=(); _VIS=()
_PX_PORT=(); _PX_ID=(); _PX_LABEL=()
uiStart
drawMain
#First run: there is nothing to choose from yet
listEnvironments
_NEWENV=""
if [ ${#_ENVIRONMENTS[@]} -eq 0 ] && ! setupEnvironment; then
	cleanup
	echo "No environment was set up. Run ./run.sh again, or copy .env.example to .env and fill it in."
	exit 1
fi
if ! selectEnvironment "${_NEWENV}"; then
	#A message means the settings are not usable, so offer to correct them
	err=${_MSGTEXT}
	if [ -z "${err}" ] || ! setupEnvironment "${_PICK}" || ! selectEnvironment "${_NEWENV}"; then
		cleanup
		[ -n "${err}" ] && echo "${err}"
		exit 1
	fi
fi
mainLoop
