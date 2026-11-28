#!/usr/bin/env python3

import argparse
from datetime import datetime
import json
import os
import sys

DEFAULT_APP_DATA_DIRS = (
    "~/.gemini/antigravity-cli",
    "~/.gemini/antigravity",
    "~/.gemini/antigravity-ide",
)

TOKEN_FIELDS = (
    "input_tokens",
    "cache_read_tokens",
    "output_tokens",
)


def parse_args():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app-data-dir")
    parser.add_argument("targets", nargs="+")
    return parser.parse_args()


def candidate_app_data_dirs(app_data_dir):
    if app_data_dir:
        return [os.path.expanduser(app_data_dir)]
    dirs = []
    for raw_dir in DEFAULT_APP_DATA_DIRS:
        dirs.append(os.path.expanduser(raw_dir))
    return dirs


def resolve_transcript_path(target, app_data_dir):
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
    raise FileNotFoundError(f"Transcript not found for {target}")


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


def has_token_fields(step):
    for field in TOKEN_FIELDS:
        if field in step:
            return True
    return False


def summarize_transcript(conversation_id, path):
    models = []
    turns = 0
    tool_calls = 0
    input_tokens = 0
    cache_read_tokens = 0
    output_tokens = 0
    last_context_tokens = 0
    earliest_time = None
    latest_time = None
    started_at = None
    ended_at = None

    with open(path, encoding="utf-8") as handle:
        for raw_line in handle:
            line = raw_line.strip()
            if not line:
                continue
            step = json.loads(line)

            raw_created_at = step.get("created_at")
            parsed_time = parse_timestamp(raw_created_at)
            if parsed_time is not None:
                if earliest_time is None or parsed_time < earliest_time:
                    earliest_time = parsed_time
                    started_at = raw_created_at
                if latest_time is None or parsed_time > latest_time:
                    latest_time = parsed_time
                    ended_at = raw_created_at

            if step.get("source") != "MODEL":
                continue

            model_name = step.get("model")
            if model_name and model_name not in models:
                models.append(model_name)

            step_tool_calls = step.get("tool_calls")
            if isinstance(step_tool_calls, list):
                tool_calls += len(step_tool_calls)

            if has_token_fields(step):
                turns += 1
                step_input = read_int(step, "input_tokens")
                step_cache_read = read_int(step, "cache_read_tokens")
                step_output = read_int(step, "output_tokens")
                input_tokens += step_input
                cache_read_tokens += step_cache_read
                output_tokens += step_output
                last_context_tokens = step_input + step_cache_read

    total_tokens = input_tokens + cache_read_tokens + output_tokens
    duration_seconds = 0.0
    if earliest_time is not None and latest_time is not None:
        duration_seconds = round((latest_time - earliest_time).total_seconds(), 1)

    return {
        "conversation_id": conversation_id,
        "models": models,
        "turns": turns,
        "tool_calls": tool_calls,
        "input_tokens": input_tokens,
        "cache_read_tokens": cache_read_tokens,
        "output_tokens": output_tokens,
        "total_tokens": total_tokens,
        "last_context_tokens": last_context_tokens,
        "started_at": started_at,
        "ended_at": ended_at,
        "duration_seconds": duration_seconds,
    }


def build_aggregate(summaries):
    models = []
    turns = 0
    tool_calls = 0
    input_tokens = 0
    cache_read_tokens = 0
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
        output_tokens += summary["output_tokens"]
        total_tokens += summary["total_tokens"]
        duration_seconds += summary["duration_seconds"]

    return {
        "models": models,
        "turns": turns,
        "tool_calls": tool_calls,
        "input_tokens": input_tokens,
        "cache_read_tokens": cache_read_tokens,
        "output_tokens": output_tokens,
        "total_tokens": total_tokens,
        "duration_seconds": round(duration_seconds, 1),
    }


def main():
    args = parse_args()
    summaries = []
    for target in args.targets:
        try:
            conversation_id, path = resolve_transcript_path(target, args.app_data_dir)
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
