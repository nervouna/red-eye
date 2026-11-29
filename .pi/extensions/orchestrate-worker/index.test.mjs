import assert from "node:assert/strict";
import test from "node:test";
import {
	createMutex,
	createPrWatchState,
	createReviewRounds,
	fillDeliveryRecord,
	parseCodexReview,
	resolveExpectedHeadSha,
	resolveReactionSince,
} from "./helpers.mjs";

const bot = { login: "chatgpt-codex-connector[bot]" };

function reviewState(commitSha, status, flags = {}, user = bot) {
	const data = { code_review: { commit_sha: commitSha, status, ...flags } };
	return { user, body: `<!-- codex-review-state:v1 ${JSON.stringify(data)} -->` };
}

test("worktree operations queue in order and continue after a rejected operation", async () => {
	const lock = createMutex();
	const events = [];
	const hold = Promise.withResolvers();
	const entered = Promise.withResolvers();
	const add = lock(async () => {
		events.push("add started");
		entered.resolve();
		await hold.promise;
		events.push("add finished");
		throw new Error("add failed");
	});
	const failure = assert.rejects(add, /add failed/);
	const remove = lock(async () => events.push("remove"));
	const nextAdd = lock(async () => events.push("next add"));
	await entered.promise;
	assert.deepEqual(events, ["add started"]);
	hold.resolve();
	await Promise.all([failure, remove, nextAdd]);
	assert.deepEqual(events, ["add started", "add finished", "remove", "next add"]);
});

test("only valid Codex state for the watched commit can complete the gate", () => {
	const stale = reviewState("previous", "completed");
	const spoof = reviewState("head", "completed", {}, { login: "contributor" });
	const malformed = { user: bot, body: "<!-- codex-review-state:v1 {oops} -->" };
	const comments = [stale, spoof, malformed];
	assert.equal(parseCodexReview(comments, [], [], "head", 0).status, "pending");
	assert.equal(parseCodexReview([...comments, reviewState("head", "completed")], [], [], "head", 0).status, "passed");
});

test("inline findings belong to their original commit, not the remapped diff", () => {
	const finding = {
		user: bot,
		original_commit_id: "head",
		commit_id: "moved",
		body: "**<sub><sub>![P1 Badge](https://img.shields.io/badge/P1-orange)</sub></sub>  Preserve unsaved edits**\n\nDetails.",
		path: "Sources/Editor.swift",
		line: null,
		original_line: 19,
	};
	const remapped = { ...finding, original_commit_id: "old", commit_id: "head" };
	const reply = { ...finding, in_reply_to_id: 73 };
	const human = { ...finding, user: { login: "contributor" } };
	assert.deepEqual(parseCodexReview([], [remapped, finding, reply, human], [], "head", 0), {
		status: "findings",
		findings: [{ path: "Sources/Editor.swift", line: 19, severity: "P1", excerpt: "Preserve unsaved edits" }],
	});
});

test("a state reporting unresolved findings does not pass without inline comments", () => {
	const comments = [reviewState("head", "completed", { has_any_findings: true, has_unresolved_findings: true })];
	assert.deepEqual(parseCodexReview(comments, [], [], "head", 0), { status: "findings", findings: [] });
});

test("a pending same-head security review keeps the Codex gate open", () => {
	const state = (securityStatus) => ({
		user: bot,
		body: `<!-- codex-review-state:v1 {"code_review":{"commit_sha":"head","status":"completed"},"security_review":{"commit_sha":"head","status":"${securityStatus}"}} -->`,
	});
	assert.equal(parseCodexReview([state("in_progress")], [], [], "head", 0).status, "pending");
	assert.equal(parseCodexReview([state("completed")], [], [], "head", 0).status, "passed");
});

test("a Codex thumbs-up fallback must be fresh and cannot override commit-specific state", () => {
	const start = Date.parse("2026-11-28T12:00:00Z");
	const fresh = { user: bot, content: "+1", created_at: "2026-11-28T12:00:10Z" };
	const old = { ...fresh, created_at: "2026-11-28T11:59:59Z" };
	const human = { ...fresh, user: { login: "contributor" } };
	assert.equal(parseCodexReview([], [], [old, human], "head", start).status, "pending");
	assert.equal(parseCodexReview([], [], [fresh], "head", start).status, "passed");
	assert.equal(parseCodexReview([reviewState("old", "completed")], [], [fresh], "head", start).status, "pending");
	assert.equal(parseCodexReview([reviewState("head", "in_progress")], [], [fresh], "head", start).status, "pending");
});

test("rewatching a commit does not use another round, and limits are isolated per PR and repo", () => {
	const round = createReviewRounds();
	assert.deepEqual(round("GitHub.com/Owner/Repo", 7, "first", 2), { round: 1, allowed: true });
	assert.deepEqual(round("github.com/owner/repo", 7, "first", 2), { round: 1, allowed: true });
	assert.deepEqual(round("github.com/owner/repo", 7, "second", 2), { round: 2, allowed: true });
	assert.deepEqual(round("github.com/owner/repo", 7, "third", 2), { round: 3, allowed: false });
	assert.deepEqual(round("github.com/owner/repo", 8, "third", 2), { round: 1, allowed: true });
	assert.deepEqual(round("github.com/other/repo", 7, "third", 2), { round: 1, allowed: true });
});

const deliveryHeader = "| Implementer model | Implementer tokens | Rework rounds | Dispatch to merge | Defects found in review | Defects found in acceptance |";
const deliveryRule = "|---|---|---|---|---|---|";

test("delivery metrics fill only empty cells, preserving manual entries and the rest of the PR body", () => {
	const prefix = ["## Summary", "Closes #42", "", "## Delivery record", "", deliveryHeader, deliveryRule, ""].join("\r\n");
	const suffix = "\r\n\r\n## Follow-up\r\nNo action.";
	const body = `${prefix}| | | | | 2 | none |${suffix}`;
	const values = ["model|variant", "1820 (14 tool calls)", 0, "60s (45s implementation)", 0, 0];
	assert.equal(fillDeliveryRecord(body, values), `${prefix}| model\\|variant | 1820 (14 tool calls) | 0 | 60s (45s implementation) | 2 | none |${suffix}`);
});

test("a table outside the Delivery record section is left unchanged", () => {
	const body = `## Delivery record\n\n## Other data\n${deliveryHeader}\n${deliveryRule}\n| | | | | | |`;
	assert.equal(fillDeliveryRecord(body, ["model", 123, 0]), body);
});

test("finalize_pr head verification rejects mismatched live heads and preserves the exact accepted SHA", () => {
	const acceptedSha = "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678";
	const unreviewedSha = "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef";
	assert.throws(() => resolveExpectedHeadSha(unreviewedSha, acceptedSha), /does not match expected/);
	assert.equal(resolveExpectedHeadSha(acceptedSha, acceptedSha), acceptedSha);
	assert.equal(resolveExpectedHeadSha(acceptedSha, acceptedSha.slice(0, 8)), acceptedSha);

	const state = createPrWatchState();
	state.markAcceptedHead("GitHub.com/Nervouna/red-eye", 46, acceptedSha);
	assert.equal(state.getAcceptedHead("github.com/nervouna/red-eye", 46), acceptedSha);
	assert.throws(
		() => resolveExpectedHeadSha(unreviewedSha, state.getAcceptedHead("github.com/nervouna/red-eye", 46)),
		/does not match expected/,
	);
});

test("pre-existing Codex thumbs-up after commit timestamp passes when not requesting review, and passed state persists per SHA", () => {
	const commitMs = Date.parse("2026-11-28T11:55:00Z");
	const watchStartMs = Date.parse("2026-11-28T12:00:00Z");
	const reaction = { user: bot, content: "+1", created_at: "2026-11-28T11:58:00Z" };

	const passiveSince = resolveReactionSince({
		requestCodexReview: false,
		requested: false,
		commitTimestampMs: commitMs,
		startedAtMs: watchStartMs,
	});
	assert.equal(passiveSince, commitMs);
	assert.equal(parseCodexReview([], [], [reaction], "head-a", passiveSince).status, "passed");

	const activeSince = resolveReactionSince({
		requestCodexReview: true,
		requested: true,
		commitTimestampMs: commitMs,
		requestTimestampMs: watchStartMs,
		startedAtMs: watchStartMs,
	});
	assert.equal(activeSince, watchStartMs);
	assert.equal(parseCodexReview([], [], [reaction], "head-a", activeSince).status, "pending");

	const state = createPrWatchState();
	assert.equal(state.hasCodexPassed("github.com/nervouna/red-eye", 46, "head-a"), false);
	state.markCodexPassed("GitHub.com/Nervouna/red-eye", 46, "HEAD-A");
	assert.equal(state.hasCodexPassed("github.com/nervouna/red-eye", 46, "head-a"), true);
	assert.equal(state.hasCodexPassed("github.com/nervouna/red-eye", 46, "head-b"), false);
	assert.equal(state.hasCodexPassed("github.com/nervouna/red-eye", 47, "head-a"), false);
});
