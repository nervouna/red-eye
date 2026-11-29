import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { type Commands, commandRunner, resolveRepository } from "./commands.ts";
import { createReviewRounds, parseCodexReview } from "./helpers.mjs";

const WatchParams = Type.Object({
	prNumber: Type.Integer({ minimum: 1 }),
	repo: Type.Optional(Type.String({ description: "GitHub OWNER/REPO or HOST/OWNER/REPO; defaults to the current repo" })),
	commitSha: Type.Optional(Type.String({ pattern: "^[0-9a-fA-F]{7,40}$", description: "Current PR head SHA; defaults to the head when the watch starts" })),
	waitForCI: Type.Optional(Type.Boolean({ default: true })),
	waitForCodex: Type.Optional(Type.Boolean({ default: true })),
	requestCodexReview: Type.Optional(Type.Boolean({ default: false })),
	maxReviewRounds: Type.Optional(Type.Integer({ minimum: 1, default: 2 })),
	pollIntervalSeconds: Type.Optional(Type.Number({ minimum: 1, maximum: 86_400, default: 15 })),
	timeoutSeconds: Type.Optional(Type.Number({ minimum: 1, maximum: 86_400, default: 600 })),
});

interface Check {
	bucket: string;
	name: string;
	link: string;
}

interface GateResult {
	watchId: string;
	prNumber: number;
	commitSha?: string;
	repo?: string;
	ci: string;
	ciFailureTail?: string;
	codex: string;
	findings: ReturnType<typeof parseCodexReview>["findings"];
	reviewRound: number;
	maxReviewRounds: number;
	outcome?: string;
}

async function readChecks(commands: Commands, pr: string, repo: string) {
	const result = await commands.run("gh", ["pr", "checks", pr, "--repo", repo, "--json", "bucket,name,link"]);
	if (!result.killed && !result.truncated) {
		if (result.stdout.trim().startsWith("[")) return JSON.parse(result.stdout) as Check[];
		if (/no checks reported/i.test(result.stderr)) return [];
	}
	throw new Error(`Could not read CI checks: ${result.stderr.trim().slice(-500) || `exit ${result.code}`}`);
}

async function checkFailureTail(commands: Commands, repo: string, checks: Check[]) {
	const tail = checks.slice(-5).map((check) => `${check.name}: ${check.bucket}${check.link ? ` (${check.link})` : ""}`);
	const action = checks.find((check) => /\/actions\/runs\/\d+/.test(check.link));
	const runId = action?.link.match(/\/actions\/runs\/(\d+)/)?.[1];
	if (runId) {
		const result = await commands.run("gh", ["run", "view", runId, "--repo", repo, "--log-failed"], { timeout: 8000 });
		if (result.code === 0 && result.stdout.trim()) tail.push(result.stdout.trim().split("\n").slice(-8).join("\n"));
	}
	return tail.join("\n").slice(-1800);
}

function formatResult(result: GateResult) {
	const lines = [
		`PR #${result.prNumber} (${result.repo ?? "repo unresolved"}, ${result.commitSha ?? "head unresolved"}): ${result.outcome}`,
		`CI: ${result.ci}; Codex: ${result.codex}; reviewRound: ${result.reviewRound} / ${result.maxReviewRounds}`,
	];
	if (result.ciFailureTail) lines.push(result.ciFailureTail);
	for (const finding of result.findings.slice(0, 8)) {
		lines.push(`- ${finding.path}:${finding.line ?? "?"} ${finding.severity}: ${finding.excerpt}`);
	}
	if (result.findings.length > 8) lines.push(`(${result.findings.length - 8} more inline findings)`);
	return lines.join("\n");
}

export function registerPrWatch(pi: ExtensionAPI) {
	const active = new Map<string, () => void>();
	const inFlight = new Set<Promise<void>>();
	const reviewRound = createReviewRounds();
	const recorded = new Set<string>();
	const requests = new Set<string>();
	const roundEntryType = "orchestrate-pr-round";
	let sequence = 0;

	interface RoundEntry {
		repo: string;
		prNumber: number;
		sha: string;
		requested: boolean;
	}
	const roundKey = (entry: RoundEntry) => `${entry.repo.toLowerCase()}#${entry.prNumber}@${entry.sha}`;
	pi.on("session_start", (_event, ctx) => {
		for (const entry of ctx.sessionManager.getEntries()) {
			if (entry.type !== "custom" || entry.customType !== roundEntryType || !entry.data) continue;
			const round = entry.data as RoundEntry;
			reviewRound(round.repo, round.prNumber, round.sha, Infinity);
			const key = roundKey(round);
			recorded.add(key);
			if (round.requested) requests.add(key);
		}
	});

	pi.registerTool({
		name: "watch_pr",
		label: "Watch PR",
		description: "Watch a PR head for CI and Codex without blocking. Sends a pr-gate-result follow-up when the gates settle, fail, or time out.",
		parameters: WatchParams,
		async execute(_toolCallId, params, signal, _onUpdate, ctx) {
			signal?.throwIfAborted();
			const watchId = `pr-${params.prNumber}-watch-${++sequence}`;
			const pr = String(params.prNumber);
			const startedAt = Date.now();
			const controller = new AbortController();
			const commands = commandRunner(pi, ctx.cwd, controller.signal);
			const result: GateResult = {
				watchId, prNumber: params.prNumber, repo: params.repo, commitSha: params.commitSha,
				ci: (params.waitForCI ?? true) ? "pending" : "skipped",
				codex: (params.waitForCodex ?? true) ? "pending" : "skipped",
				findings: [], reviewRound: 0, maxReviewRounds: params.maxReviewRounds ?? 2,
			};
			let repo: Awaited<ReturnType<typeof resolveRepository>>;
			let pollTimer: ReturnType<typeof setTimeout>;
			let deadlineTimer: ReturnType<typeof setTimeout>;
			let reactionSince = startedAt;

			const stop = () => {
				active.delete(watchId);
				clearTimeout(pollTimer);
				clearTimeout(deadlineTimer);
				controller.abort();
			};
			const finish = (outcome: string) => {
				if (!active.has(watchId)) return;
				stop();
				result.outcome = outcome;
				try {
					pi.sendMessage({
						customType: "pr-gate-result", content: formatResult(result), display: true, details: { ...result },
					}, { triggerTurn: true, deliverAs: "followUp" });
				} catch (error) {
					if (ctx.hasUI) ctx.ui.notify(`Could not deliver ${watchId}: ${String(error)}`, "error");
				}
			};
			const currentHead = async () => {
				const response = await commands.checked("gh", ["pr", "view", pr, "--repo", repo.selector, "--json", "headRefOid"]);
				return JSON.parse(response).headRefOid as string;
			};
			const api = async (endpoint: string) => {
				const response = await commands.checked("gh", ["api", "--hostname", repo.host, "--paginate", "--slurp", `repos/${repo.name}/${endpoint}?per_page=100`]);
				return JSON.parse(response).flat();
			};
			const initialize = async () => {
				repo = await resolveRepository(commands, params.repo);
				result.repo = repo.selector;
				const head = await currentHead();
				if (result.commitSha && !head.startsWith(result.commitSha.toLowerCase())) {
					throw new Error(`Requested commit is not the current PR head (${head}).`);
				}
				result.commitSha = head;
				if (result.codex === "skipped" && !params.requestCodexReview) return;
				const round = reviewRound(repo.selector, params.prNumber, head, result.maxReviewRounds);
				result.reviewRound = round.round;
				if (!round.allowed) {
					result.codex = "round limit exceeded";
					throw new Error("Codex review round limit exceeded.");
				}
				const entry = { repo: repo.selector, prNumber: params.prNumber, sha: head, requested: false };
				const key = roundKey(entry);
				entry.requested = (params.requestCodexReview ?? false) && !requests.has(key);
				if (!recorded.has(key) || entry.requested) {
					pi.appendEntry(roundEntryType, entry);
					recorded.add(key);
				}
				if (!entry.requested) return;
				requests.add(key);
				reactionSince = Date.now();
				await commands.checked("gh", ["pr", "comment", pr, "--repo", repo.selector, "--body", "@codex review"]);
			};
			const readCodex = async () => {
				const [comments, inline] = await Promise.allSettled([api(`issues/${pr}/comments`), api(`pulls/${pr}/comments`)]);
				if (comments.status === "rejected") throw comments.reason;
				if (inline.status === "rejected") throw inline.reason;
				const review = parseCodexReview(comments.value, inline.value, [], result.commitSha, reactionSince);
				if (review.status !== "pending") return review;
				const reactions = await api(`issues/${pr}/reactions`);
				return parseCodexReview(comments.value, inline.value, reactions, result.commitSha, reactionSince);
			};
			const readCI = async () => {
				const checks = await readChecks(commands, pr, repo.selector);
				const failures = checks.filter((check) => check.bucket === "fail" || check.bucket === "cancel");
				if (failures.length) {
					return { status: "failed", tail: await checkFailureTail(commands, repo.selector, failures) };
				}
				const passed = checks.length && checks.every((check) => check.bucket === "pass" || check.bucket === "skipping");
				return { status: passed ? "passed" : "pending" };
			};
			const poll = async () => {
				if (!repo) await initialize();
				else if (await currentHead() !== result.commitSha) throw new Error("PR head changed; start a new watch for the new SHA.");
				const [ci, codex] = await Promise.allSettled([
					result.ci !== "skipped" ? readCI() : undefined,
					result.codex !== "skipped" ? readCodex() : undefined,
				]);
				if (await currentHead() !== result.commitSha) throw new Error("PR head changed during polling; the results were discarded.");
				if (ci.status === "fulfilled" && ci.value) {
					result.ci = ci.value.status;
					result.ciFailureTail = ci.value.tail;
				}
				if (codex.status === "fulfilled" && codex.value) {
					result.codex = codex.value.status;
					result.findings = codex.value.findings;
				}
				if (ci.status === "rejected") {
					result.ci = "error";
					throw ci.reason;
				}
				if (codex.status === "rejected") {
					result.codex = "error";
					throw codex.reason;
				}
				if (result.ci === "failed" || result.codex === "failed") finish("gate failed");
				else if (result.ci !== "pending" && result.codex !== "pending") finish("gates settled");
				else if (active.has(watchId)) schedule((params.pollIntervalSeconds ?? 15) * 1000);
			};
			const schedule = (delay: number) => {
				pollTimer = setTimeout(() => {
					const task = poll().catch((error: unknown) => {
						finish(error instanceof Error ? error.message : String(error));
					});
					inFlight.add(task);
					void task.then(() => inFlight.delete(task), () => inFlight.delete(task));
				}, delay);
				pollTimer.unref();
			};

			active.set(watchId, stop);
			deadlineTimer = setTimeout(() => finish("timed out"), (params.timeoutSeconds ?? 600) * 1000);
			deadlineTimer.unref();
			schedule(0);
			return { content: [{ type: "text", text: `Started ${watchId}. A pr-gate-result message will report the outcome.` }], details: { watchId } };
		},
	});

	return async () => {
		for (const stop of active.values()) stop();
		await Promise.allSettled(inFlight);
	};
}
