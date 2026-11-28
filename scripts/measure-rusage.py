#!/usr/bin/env python3
import argparse
import ctypes
import ctypes.util
import json
import sys
import time

RUSAGE_INFO_V4 = 4


class MachTimebaseInfo(ctypes.Structure):
    _fields_ = [
        ("numer", ctypes.c_uint32),
        ("denom", ctypes.c_uint32),
    ]


class RUsageInfoV4(ctypes.Structure):
    _fields_ = [
        ("ri_uuid", ctypes.c_uint8 * 16),
        ("ri_user_time", ctypes.c_uint64),
        ("ri_system_time", ctypes.c_uint64),
        ("ri_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_interrupt_wkups", ctypes.c_uint64),
        ("ri_pageins", ctypes.c_uint64),
        ("ri_wired_size", ctypes.c_uint64),
        ("ri_resident_size", ctypes.c_uint64),
        ("ri_phys_footprint", ctypes.c_uint64),
        ("ri_proc_start_abstime", ctypes.c_uint64),
        ("ri_proc_exit_abstime", ctypes.c_uint64),
        ("ri_child_user_time", ctypes.c_uint64),
        ("ri_child_system_time", ctypes.c_uint64),
        ("ri_child_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_child_interrupt_wkups", ctypes.c_uint64),
        ("ri_child_pageins", ctypes.c_uint64),
        ("ri_child_elapsed_abstime", ctypes.c_uint64),
        ("ri_diskio_bytesread", ctypes.c_uint64),
        ("ri_diskio_byteswritten", ctypes.c_uint64),
        ("ri_cpu_time_qos_default", ctypes.c_uint64),
        ("ri_cpu_time_qos_maintenance", ctypes.c_uint64),
        ("ri_cpu_time_qos_background", ctypes.c_uint64),
        ("ri_cpu_time_qos_utility", ctypes.c_uint64),
        ("ri_cpu_time_qos_legacy", ctypes.c_uint64),
        ("ri_cpu_time_qos_user_initiated", ctypes.c_uint64),
        ("ri_cpu_time_qos_user_interactive", ctypes.c_uint64),
        ("ri_billed_system_time", ctypes.c_uint64),
        ("ri_serviced_system_time", ctypes.c_uint64),
        ("ri_logical_writes", ctypes.c_uint64),
        ("ri_lifetime_max_phys_footprint", ctypes.c_uint64),
        ("ri_instructions", ctypes.c_uint64),
        ("ri_cycles", ctypes.c_uint64),
        ("ri_billed_energy", ctypes.c_uint64),
        ("ri_serviced_energy", ctypes.c_uint64),
        ("ri_interval_max_phys_footprint", ctypes.c_uint64),
        ("ri_runnable_time", ctypes.c_uint64),
    ]


libsystem_path = ctypes.util.find_library("System") or "/usr/lib/libSystem.B.dylib"
libsystem = ctypes.CDLL(libsystem_path)

libsystem.mach_timebase_info.argtypes = [ctypes.POINTER(MachTimebaseInfo)]
libsystem.mach_timebase_info.restype = ctypes.c_int

libsystem.proc_pid_rusage.argtypes = [
    ctypes.c_int,
    ctypes.c_int,
    ctypes.POINTER(RUsageInfoV4),
]
libsystem.proc_pid_rusage.restype = ctypes.c_int

libsystem.proc_listchildpids.argtypes = [
    ctypes.c_int,
    ctypes.c_void_p,
    ctypes.c_int,
]
libsystem.proc_listchildpids.restype = ctypes.c_int


def get_timebase_ns_per_tick() -> float:
    info = MachTimebaseInfo()
    rc = libsystem.mach_timebase_info(ctypes.byref(info))
    if rc != 0 or info.denom == 0:
        return 1.0
    return info.numer / info.denom


def read_rusage(pid: int) -> RUsageInfoV4 | None:
    info = RUsageInfoV4()
    rc = libsystem.proc_pid_rusage(pid, RUSAGE_INFO_V4, ctypes.byref(info))
    if rc != 0 or info.ri_proc_exit_abstime != 0:
        return None
    return info


def list_direct_children(ppid: int) -> list[int]:
    capacity = 256
    while True:
        buf = (ctypes.c_int32 * capacity)()
        buf_bytes = ctypes.sizeof(buf)
        written = libsystem.proc_listchildpids(ppid, ctypes.byref(buf), buf_bytes)
        if written <= 0:
            return []
        count = written // ctypes.sizeof(ctypes.c_int32)
        if count < capacity:
            return [int(buf[i]) for i in range(count) if buf[i] > 0]
        capacity *= 2


def list_descendants(root_pid: int) -> list[int]:
    seen: set[int] = {root_pid}
    queue: list[int] = [root_pid]
    descendants: list[int] = []

    while queue:
        current = queue.pop(0)
        for child in list_direct_children(current):
            if child not in seen:
                seen.add(child)
                descendants.append(child)
                queue.append(child)
    return descendants


def cpu_ticks(info: RUsageInfoV4) -> int:
    return int(info.ri_user_time) + int(info.ri_system_time)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Sample macOS proc_pid_rusage metrics for a process and its child tree."
    )
    parser.add_argument("--pid", type=int, required=True, help="Target process ID")
    parser.add_argument(
        "--duration", type=float, default=5.0, help="Sampling duration in seconds"
    )
    parser.add_argument(
        "--interval", type=float, default=0.5, help="Sampling interval in seconds"
    )
    args = parser.parse_args()

    if args.pid <= 0:
        print("Invalid --pid: must be > 0", file=sys.stderr)
        return 1
    if args.duration < 0:
        print("Invalid --duration: must be >= 0", file=sys.stderr)
        return 1
    if args.interval <= 0:
        print("Invalid --interval: must be > 0", file=sys.stderr)
        return 1

    ns_per_tick = get_timebase_ns_per_tick()
    start_info = read_rusage(args.pid)
    if start_info is None:
        print(f"Failed to read rusage for pid {args.pid}", file=sys.stderr)
        return 1

    start_wall = time.monotonic()
    start_cpu_ticks = cpu_ticks(start_info)
    end_info = start_info

    app_footprints: list[int] = []
    child_footprints: list[int] = []
    max_child_count = 0

    prev_child_ticks: dict[int, int] = {}
    for cpid in list_descendants(args.pid):
        cinfo = read_rusage(cpid)
        if cinfo is not None:
            prev_child_ticks[cpid] = cpu_ticks(cinfo)
    total_child_cpu_ticks = 0

    deadline = start_wall + args.duration
    while True:
        info = read_rusage(args.pid)
        if info is None:
            print(
                f"Target process {args.pid} exited before sampling duration ({args.duration}s) completed",
                file=sys.stderr,
            )
            return 1
        end_info = info
        app_footprints.append(int(info.ri_phys_footprint))

        descendants = list_descendants(args.pid)
        if len(descendants) > max_child_count:
            max_child_count = len(descendants)

        sample_child_footprint = 0
        next_child_ticks: dict[int, int] = {}
        for cpid in descendants:
            cinfo = read_rusage(cpid)
            if cinfo is None:
                continue
            sample_child_footprint += int(cinfo.ri_phys_footprint)
            cticks = cpu_ticks(cinfo)
            next_child_ticks[cpid] = cticks
            if cpid in prev_child_ticks and cticks >= prev_child_ticks[cpid]:
                total_child_cpu_ticks += cticks - prev_child_ticks[cpid]
        prev_child_ticks = next_child_ticks
        child_footprints.append(sample_child_footprint)

        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        time.sleep(min(args.interval, remaining))

    end_wall = time.monotonic()
    elapsed_wall_ns = max((end_wall - start_wall) * 1e9, 1.0)
    app_cpu_ns = max(cpu_ticks(end_info) - start_cpu_ticks, 0) * ns_per_tick
    avg_cpu_percent = (app_cpu_ns / elapsed_wall_ns) * 100.0

    child_cpu_ns = max(total_child_cpu_ticks, 0) * ns_per_tick
    child_avg_cpu_percent = (child_cpu_ns / elapsed_wall_ns) * 100.0

    samples = len(app_footprints)
    if samples == 0:
        print(f"No samples collected for pid {args.pid}", file=sys.stderr)
        return 1

    avg_footprint_bytes = round(sum(app_footprints) / samples)
    avg_footprint_mib = round(avg_footprint_bytes / (1024 * 1024), 2)

    avg_child_footprint_bytes = round(sum(child_footprints) / samples)
    avg_child_footprint_mib = round(avg_child_footprint_bytes / (1024 * 1024), 2)

    result = {
        "pid": args.pid,
        "samples": samples,
        "phys_footprint_bytes": avg_footprint_bytes,
        "phys_footprint_mib": avg_footprint_mib,
        "avg_cpu_percent": round(avg_cpu_percent, 4),
        "child_count": max_child_count,
        "children": {
            "phys_footprint_bytes": avg_child_footprint_bytes,
            "phys_footprint_mib": avg_child_footprint_mib,
            "avg_cpu_percent": round(child_avg_cpu_percent, 4),
        },
    }
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
