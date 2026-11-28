#!/usr/bin/env python3

import argparse
from datetime import datetime
import glob
import json
import os
import sys

DEFAULT_APP_DATA_DIRS = (
    "~/.gemini/antigravity-cli",
    "~/.gemini/antigravity",
    "~/.gemini/antigravity-ide",
)

DEFAULT_PI_AGENT_DIRS = (
    "~/.pi/agent",
    "~/Library/Application Support/Pi/agent",
)

ANTIGRAVITY_TOKEN_FIELDS = (
    "input_tokens",
    "cache_read_tokens",
    "output_tokens",
)

PI_USAGE_FIELDS = (
    "input",
    "cacheRead",
    "cacheWrite",
    "output",
)


def parse_args():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app-data-dir")
    parser.add_argument("--pi-agent-dir")
    parser.add_argument("targets", nargs="+")
    return parser.parse_args()


def candidate_app_data_dirs(app_data_dir):
    if app_data_dir:
        return [os.path.expanduser(app_data_dir)]
    return [os.path.expanduser(raw_dir) for raw_dir in DEFAULT_APP_DATA_DIRS]


def candidate_pi_agent_dirs(pi_agent_dir):
    if pi_agent_dir:
        return [os.path.expanduser(pi_agent_dir)]
    dirs = []
    env_dir = os.environ.get("PI_CODING_AGENT_DIR")
    if env_dir:
        dirs.append(os.path.expanduser(env_dir))
    for raw_dir in DEFAULT_PI_AGENT_DIRS:
        expanded = os.path.expanduser(raw_dir)
        if expanded not in dirs:
            dirs.append(expanded)
    return dirs


def extract_pi_session_id(path):
    stem = os.path.splitext(os.path.basename(path))[0]
    if "_" in stem:
        return stem.split("_", 1)[1]
    return stem


def resolve_pi_session_path(target, pi_agent_dir):
    exact_matches = []
    prefix_matches = []
    for base_dir in candidate_pi_agent_dirs(pi_agent_dir):
        pattern = os.path.join(base_dir, "sessions", "*", "*.jsonl")
        for candidate in sorted(glob.glob(pattern)):
            if not os.path.isfile(candidate):
                continue
            session_id = extract_pi_session_id(candidate)
            if session_id == target or os.path.basename(candidate) == target:
                exact_matches.append((session_id, candidate))
            elif session_id.startswith(target):
                prefix_matches.append((session_id, candidate))

    if len(exact_matches) == 1:
        return exact_matches[0]
    if len(exact_matches) > 1:
        raise FileNotFoundError(f"Ambiguous Pi session ID: {target}")
    if len(prefix_matches) == 1:
        return prefix_matches[0]
    if len(prefix_matches) > 1:
        raise FileNotFoundError(f"Ambiguous Pi session ID prefix: {target}")
    return None


def resolve_transcript_path(target, app_data_dir, pi_agent_dir):
    if os.path.isfile(target):
        return os.path.basename(target), target
    for base_dir in candidate_app_data_dirs(app_data_dir):
        candidate = os.path.join(
            base_dir,
            "brain",
            target,
            ".system_generated",
            "logs",
            "transcript.jsonl",
        )
        if os.path.isfile(candidate):
            return target, candidate
    pi_match = resolve_pi_session_path(target, pi_agent_dir)
    if pi_match is not None:
        return pi_match
    raise FileNotFoundError(f"Transcript or Pi session not found for {target}")


def parse_timestamp(raw_value):
    if not raw_value:
        return None
    normalized = raw_value
    if raw_value.endswith("Z"):
        normalized = raw_value[:-1] + "+00:00"
    return datetime.fromisoformat(normalized)


def read_int(mapping, key):
    value = mapping.get(key)
    if value is None:
        return 0
    return int(value)


def has_any_field(mapping, fields):
    for field in fields:
        if field in mapping:
            return True
    return False


def load_jsonl(path):
    records = []
    with open(path, encoding="utf-8") as handle:
        for raw_line in handle:
            line = raw_line.strip()
            if not line:
                continue
            records.append(json.loads(line))
    return records


def is_pi_session(records):
    if not records:
        return False
    first = records[0]
    if first.get("type") == "session":
        return True
    for record in records:
        record_type = record.get("type")
        if record_type == "message" and isinstance(record.get("message"), dict):
            return True
        if record_type == "usage" and isinstance(record.get("usage"), dict):
            return True
    return False


def update_time_bounds(raw_timestamp, bounds):
    parsed_time = parse_timestamp(raw_timestamp)
    if parsed_time is None:
        return
    if bounds["earliest"] is None or parsed_time < bounds["earliest"]:
        bounds["earliest"] = parsed_time
        bounds["started_at"] = raw_timestamp
    if bounds["latest"] is None or parsed_time > bounds["latest"]:
        bounds["latest"] = parsed_time
        bounds["ended_at"] = raw_timestamp


def format_duration(bounds):
    if bounds["earliest"] is None or bounds["latest"] is None:
        return 0.0
    return round((bounds["latest"] - bounds["earliest"]).total_seconds(), 1)


def summarize_antigravity_transcript(conversation_id, records):
    models = []
    turns = 0
    tool_calls = 0
    input_tokens = 0
    cache_read_tokens = 0
    cache_write_tokens = 0
    output_tokens = 0
    last_context_tokens = 0
    bounds = {
        "earliest": None,
        "latest": None,
        "started_at": None,
        "ended_at": None,
    }

    for step in records:
        update_time_bounds(step.get("created_at"), bounds)

        if step.get("source") != "MODEL":
            continue

        model_name = step.get("model")
        if model_name and model_name not in models:
            models.append(model_name)

        step_tool_calls = step.get("tool_calls")
        if isinstance(step_tool_calls, list):
            tool_calls += len(step_tool_calls)

        if has_any_field(step, ANTIGRAVITY_TOKEN_FIELDS):
            turns += 1
            step_input = read_int(step, "input_tokens")
            step_cache_read = read_int(step, "cache_read_tokens")
            step_output = read_int(step, "output_tokens")
            input_tokens += step_input
            cache_read_tokens += step_cache_read
            output_tokens += step_output
            last_context_tokens = step_input + step_cache_read

    total_tokens = input_tokens + cache_read_tokens + cache_write_tokens + output_tokens
    return {
        "conversation_id": conversation_id,
        "models": models,
        "turns": turns,
        "tool_calls": tool_calls,
        "input_tokens": input_tokens,
        "cache_read_tokens": cache_read_tokens,
        "cache_write_tokens": cache_write_tokens,
        "output_tokens": output_tokens,
        "total_tokens": total_tokens,
        "last_context_tokens": last_context_tokens,
        "started_at": bounds["started_at"],
        "ended_at": bounds["ended_at"],
        "duration_seconds": format_duration(bounds),
    }


def summarize_pi_session(conversation_id, records):
    resolved_id = conversation_id
    models = []
    turns = 0
    tool_calls = 0
    input_tokens = 0
    cache_read_tokens = 0
    cache_write_tokens = 0
    output_tokens = 0
    last_context_tokens = 0
    bounds = {
        "earliest": None,
        "latest": None,
        "started_at": None,
        "ended_at": None,
    }

    for entry in records:
        update_time_bounds(entry.get("timestamp"), bounds)
        entry_type = entry.get("type")

        if entry_type == "session":
            header_id = entry.get("id")
            if header_id:
                resolved_id = header_id
            continue

        if entry_type == "message":
            message = entry.get("message")
            if not isinstance(message, dict) or message.get("role") != "assistant":
                continue

            model_name = message.get("model")
            if model_name and model_name not in models:
                models.append(model_name)

            content = message.get("content")
            if isinstance(content, list):
                for block in content:
                    if isinstance(block, dict) and block.get("type") == "toolCall":
                        tool_calls += 1

            usage = message.get("usage")
            if isinstance(usage, dict) and has_any_field(usage, PI_USAGE_FIELDS):
                turns += 1
                step_input = read_int(usage, "input")
                step_cache_read = read_int(usage, "cacheRead")
                step_cache_write = read_int(usage, "cacheWrite")
                step_output = read_int(usage, "output")
                input_tokens += step_input
                cache_read_tokens += step_cache_read
                cache_write_tokens += step_cache_write
                output_tokens += step_output
                last_context_tokens = step_input + step_cache_read + step_cache_write
            continue

        if entry_type in ("usage", "compaction"):
            model_name = entry.get("model")
            if model_name and model_name not in models:
                models.append(model_name)

            usage = entry.get("usage")
            if isinstance(usage, dict) and has_any_field(usage, PI_USAGE_FIELDS):
                input_tokens += read_int(usage, "input")
                cache_read_tokens += read_int(usage, "cacheRead")
                cache_write_tokens += read_int(usage, "cacheWrite")
                output_tokens += read_int(usage, "output")

    total_tokens = input_tokens + cache_read_tokens + cache_write_tokens + output_tokens
    return {
        "conversation_id": resolved_id,
        "models": models,
        "turns": turns,
        "tool_calls": tool_calls,
        "input_tokens": input_tokens,
        "cache_read_tokens": cache_read_tokens,
        "cache_write_tokens": cache_write_tokens,
        "output_tokens": output_tokens,
        "total_tokens": total_tokens,
        "last_context_tokens": last_context_tokens,
        "started_at": bounds["started_at"],
        "ended_at": bounds["ended_at"],
        "duration_seconds": format_duration(bounds),
    }


def summarize_transcript(conversation_id, path):
    records = load_jsonl(path)
    if is_pi_session(records):
        return summarize_pi_session(conversation_id, records)
    return summarize_antigravity_transcript(conversation_id, records)


def build_aggregate(summaries):
    models = []
    turns = 0
    tool_calls = 0
    input_tokens = 0
    cache_read_tokens = 0
    cache_write_tokens = 0
    output_tokens = 0
    total_tokens = 0
    duration_seconds = 0.0

    for summary in summaries:
        for model_name in summary["models"]:
            if model_name not in models:
                models.append(model_name)
        turns += summary["turns"]
        tool_calls += summary["tool_calls"]
        input_tokens += summary["input_tokens"]
        cache_read_tokens += summary["cache_read_tokens"]
        cache_write_tokens += summary["cache_write_tokens"]
        output_tokens += summary["output_tokens"]
        total_tokens += summary["total_tokens"]
        duration_seconds += summary["duration_seconds"]

    return {
        "models": models,
        "turns": turns,
        "tool_calls": tool_calls,
        "input_tokens": input_tokens,
        "cache_read_tokens": cache_read_tokens,
        "cache_write_tokens": cache_write_tokens,
        "output_tokens": output_tokens,
        "total_tokens": total_tokens,
        "duration_seconds": round(duration_seconds, 1),
    }


def main():
    args = parse_args()
    summaries = []
    for target in args.targets:
        try:
            conversation_id, path = resolve_transcript_path(
                target,
                args.app_data_dir,
                args.pi_agent_dir,
            )
        except FileNotFoundError as error:
            print(str(error), file=sys.stderr)
            sys.exit(1)
        summaries.append(summarize_transcript(conversation_id, path))

    payload = {
        "conversations": summaries,
        "aggregate": build_aggregate(summaries),
    }
    print(json.dumps(payload, indent=2))


if __name__ == "__main__":
    main()
