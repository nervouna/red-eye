import * as path from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { StringEnum } from "@earendil-works/pi-ai";
import { Type } from "typebox";
import { type Commands, commandRunner, readPullRequest, resolveRepository } from "./commands.ts";
import { type createPrWatchState, fillDeliveryRecord, resolveExpectedHeadSha } from "./helpers.mjs";
import { canonicalizePath, findRepoRoot, listWorktrees, removeWorktree, stripLeadingAt } from "./worktree.ts";

const USAGE_SCRIPT = fileURLToPath(new URL("../../../.agents/skills/orchestrate/scripts/usage.py", import.meta.url));
const MERGE_METHODS = ["squash", "merge"] as const;

interface Job {
	jobId: string;
	sessionId: string;
	branch?: string;
	worktreePath: string;
	startedAt: number;
	status: string;
}

interface Usage {
	conversations: { last_context_tokens: number; started_at: string | null }[];
	aggregate: { total_tokens: number; tool_calls: number; models: string[]; duration_seconds: number };
}

async function readUsage(commands: Commands, sessions: string[]): Promise<Usage> {
	return JSON.parse(await commands.checked("python3", [USAGE_SCRIPT, "--", ...sessions]));
}

export async function workerMetadata(pi: ExtensionAPI, job: Job, signal: AbortSignal) {
	const commands = commandRunner(pi, job.worktreePath, signal);
	const openPr = async () => {
		if (!job.branch) return undefined;
		const response = await commands.checked("gh", ["pr", "view", "--json", "number,state,headRefName"], { timeout: 8000 });
		const pr = JSON.parse(response);
		if (pr.state === "OPEN" && pr.headRefName === job.branch) return pr.number as number;
	};
	const [usage, pr, behind] = await Promise.allSettled([
		readUsage(commands, [job.sessionId]),
		openPr(),
		commands.checked("git", ["rev-list", "--count", "HEAD..origin/main"]),
	]);
	const metadata: {
		last_context_tokens?: number;
		total_tokens?: number;
		tool_calls?: number;
		prNumber?: number;
		behindOriginMain?: boolean;
	} = {};
	if (usage.status === "fulfilled") {
		metadata.last_context_tokens = usage.value.conversations[0]?.last_context_tokens;
		metadata.total_tokens = usage.value.aggregate.total_tokens;
		metadata.tool_calls = usage.value.aggregate.tool_calls;
	}
	if (pr.status === "fulfilled") metadata.prNumber = pr.value;
	if (behind.status === "fulfilled" && /^\d+$/.test(behind.value.trim())) {
		metadata.behindOriginMain = Number(behind.value.trim()) > 0;
	}
	return metadata;
}

const SyncParams = Type.Object({
	jobId: Type.Optional(Type.String()),
	worktreePath: Type.Optional(Type.String()),
	branch: Type.Optional(Type.String()),
});

const FinalizeParams = Type.Object({
	prNumber: Type.Integer({ minimum: 1 }),
	expectedHeadSha: Type.Optional(
		Type.String({
			pattern: "^[0-9a-fA-F]{7,40}$",
			description: "Expected PR head commit SHA to merge; defaults to the last watch_pr accepted SHA for this PR when available.",
		}),
	),
	jobIds: Type.Optional(Type.Array(Type.String())),
	sessionIds: Type.Optional(Type.Array(Type.String())),
	reviewBody: Type.Optional(Type.String()),
	mergeMethod: Type.Optional(StringEnum(MERGE_METHODS)),
	deleteBranch: Type.Optional(Type.Boolean({ default: true })),
	pullMain: Type.Optional(Type.Boolean({ default: true })),
});

function result<T>(text: string, details: T) {
	return { content: [{ type: "text" as const, text }], details };
}

function selectJobs(jobs: Map<string, Job>, ids: string[]) {
	return ids.map((id) => {
		const job = jobs.get(id);
		if (!job) throw new Error(`Unknown jobId "${id}".`);
		return job;
	});
}

function assertIdle(jobs: Iterable<Job>, worktreePath: string) {
	for (const job of jobs) {
		if (job.status === "running" && canonicalizePath(job.worktreePath) === worktreePath) {
			throw new Error(`Worker ${job.jobId} is still running in ${worktreePath}.`);
		}
	}
}

function isProtected(branch: string) {
	return branch === "main" || branch === "master";
}

async function safeBranchTip(commands: Commands, branch: string, mergedHead: string) {
	const ref = `refs/heads/${branch}`;
	const local = await commands.run("git", ["show-ref", "--verify", "--quiet", ref]);
	if (local.code === 1) return false;
	if (local.code !== 0) throw new Error(`Could not verify local branch ${branch}: ${local.stderr.trim()}`);
	const ancestry = await commands.run("git", ["merge-base", "--is-ancestor", ref, mergedHead]);
	if (ancestry.code !== 0) throw new Error(`Kept ${branch}: could not prove its tip was included in the merged PR head ${mergedHead}.`);
	return true;
}

function deliveryValues(usage: Usage, jobs: Job[], sessions: string[]) {
	const starts = [
		...jobs.map((job) => job.startedAt),
		...usage.conversations.map((conversation) => Date.parse(conversation.started_at ?? "")),
	].filter(Number.isFinite);
	const duration = Math.round(usage.aggregate.duration_seconds);
	const elapsed = starts.length ? `${Math.max(0, Math.round((Date.now() - Math.min(...starts)) / 1000))}s ` : "";
	return [
		usage.aggregate.models.join(", "),
		`${usage.aggregate.total_tokens} (${usage.aggregate.tool_calls} tool calls)`,
		Math.max(jobs.length, sessions.length) - 1,
		`${elapsed}(${duration}s implementation)`,
	];
}

export function registerPrDelivery(
	pi: ExtensionAPI,
	jobs: Map<string, Job>,
	withWorktreeLock: <T>(operation: () => Promise<T>) => Promise<T>,
	prWatchState?: ReturnType<typeof createPrWatchState>,
) {
	pi.registerTool({
		name: "sync_pr_branch",
		label: "Sync PR Branch",
		description: "Fetch origin, merge origin/main into a clean PR worktree without rebasing, and push its branch. Aborts and reports merge conflicts.",
		parameters: SyncParams,
		async execute(_toolCallId, params, signal, _onUpdate, ctx) {
			return withWorktreeLock(async () => {
				const job = params.jobId ? selectJobs(jobs, [params.jobId])[0] : undefined;
				const repoRoot = await findRepoRoot(pi, ctx.cwd, signal);
				const worktrees = await listWorktrees(pi, repoRoot, signal);
				const rawPath = params.worktreePath ?? job?.worktreePath;
				const branch = params.branch ?? job?.branch;
				const target = rawPath
					? worktrees.find((entry) => entry.path === canonicalizePath(path.resolve(ctx.cwd, stripLeadingAt(rawPath))))
					: worktrees.find((entry) => branch && entry.branch === branch);
				if (!target?.branch || isProtected(target.branch)) throw new Error("Select a registered PR worktree on a non-protected branch.");
				if (branch && branch !== target.branch) throw new Error(`Expected branch ${branch}, found ${target.branch}.`);
				assertIdle(jobs.values(), target.path);
				const commands = commandRunner(pi, target.path, signal);
				if ((await commands.checked("git", ["status", "--porcelain"])).trim()) throw new Error("Worktree must be clean before syncing.");
				const mergeInProgress = await commands.run("git", ["rev-parse", "--verify", "--quiet", "MERGE_HEAD"]);
				if (mergeInProgress.code !== 1) throw new Error("Could not verify that the worktree has no in-progress merge.");
				await commands.checked("git", ["fetch", "origin"]);
				const merge = await commands.run("git", ["merge", "--no-edit", "origin/main"]);
				if (merge.code !== 0) {
					const recovery = commandRunner(pi, target.path);
					const conflicts = (await recovery.checked("git", ["diff", "--name-only", "--diff-filter=U", "-z"]))
						.split("\0").filter(Boolean);
					const mergeHead = await recovery.run("git", ["rev-parse", "--verify", "--quiet", "MERGE_HEAD"]);
					if (mergeHead.code === 0) await recovery.checked("git", ["merge", "--abort"]);
					if (conflicts.length) {
						if (mergeHead.code !== 0) throw new Error("Conflicts found but git did not report an in-progress merge.");
						return result(`Merge aborted; conflicting files:\n${conflicts.join("\n")}`, { conflicts });
					}
					throw new Error(`git merge failed: ${merge.stderr.trim() || `exit ${merge.code}`}`);
				}
				const commitSha = (await commands.checked("git", ["rev-parse", "HEAD"])).trim();
				await commands.checked("git", ["push", "origin", `HEAD:refs/heads/${target.branch}`]);
				return result(`Pushed ${target.branch} at ${commitSha}.`, { branch: target.branch, commitSha });
			});
		},
	});

	pi.registerTool({
		name: "finalize_pr",
		label: "Finalize PR",
		description: "After accepting a PR, record worker usage, optionally post the review, merge, fast-forward local main, and clean up safely.",
		promptGuidelines: ["Use finalize_pr only after independent acceptance and all required PR gates pass."],
		parameters: FinalizeParams,
		async execute(_toolCallId, params, signal, _onUpdate, ctx) {
			return withWorktreeLock(async () => {
				const repoRoot = await findRepoRoot(pi, ctx.cwd, signal);
				const commands = commandRunner(pi, repoRoot, signal);
				const repo = await resolveRepository(commands);
				const pr = await readPullRequest(commands, repo.selector, params.prNumber);
				const prArgs = [String(pr.number), "--repo", repo.selector];
				if (pr.state !== "OPEN" && pr.state !== "MERGED") throw new Error(`PR #${pr.number} is ${pr.state}.`);
				const worktrees = await listWorktrees(pi, repoRoot, signal);
				const target = !pr.isCrossRepository && !isProtected(pr.headRefName)
					? worktrees.find((entry) => entry.branch === pr.headRefName)
					: undefined;
				if (target) assertIdle(jobs.values(), target.path);
				const knownJobs = [...jobs.values()].filter((job) => target?.path === canonicalizePath(job.worktreePath) && job.branch === pr.headRefName);
				const explicitJobs = selectJobs(jobs, params.jobIds ?? []);
				if (explicitJobs.some((job) => job.status === "running")) throw new Error("Wait for all associated workers to finish.");
				const selected = explicitJobs.length || params.sessionIds?.length
					? [...new Set([...explicitJobs, ...knownJobs.filter((job) => params.sessionIds?.includes(job.sessionId))])]
					: knownJobs;
				const sessions = [...new Set([...selected.map((job) => job.sessionId), ...(params.sessionIds ?? [])])];
				const deleteBranch = params.deleteBranch ?? true;
				const notes: string[] = [];
				const expectedHead = params.expectedHeadSha ?? prWatchState?.getAcceptedHead(repo.selector, pr.number);
				const targetHeadSha = resolveExpectedHeadSha(pr.headRefOid, expectedHead);
				if (pr.state === "OPEN") {
					if (sessions.length) {
						const usage = await readUsage(commands, sessions);
						const body = fillDeliveryRecord(pr.body, deliveryValues(usage, selected, sessions));
						if (body !== pr.body) {
							await commands.checked("gh", ["pr", "edit", ...prArgs, "--body", body]);
							notes.push("Updated the delivery record.");
						}
					} else {
						notes.push("No associated sessions; the delivery record was left unchanged.");
					}
					if (params.reviewBody?.trim()) await commands.checked("gh", ["pr", "comment", ...prArgs, "--body", params.reviewBody]);
					const merge = ["pr", "merge", ...prArgs, `--${params.mergeMethod ?? "squash"}`, "--match-head-commit", targetHeadSha];
					if (deleteBranch) merge.push("--delete-branch");
					const outcome = await commands.run("gh", merge);
					const confirmed = await readPullRequest(commands, repo.selector, pr.number);
					if (confirmed.state !== "MERGED" || confirmed.headRefOid !== targetHeadSha) {
						throw new Error(`Merge not confirmed for PR #${pr.number} at ${targetHeadSha}; local cleanup skipped. ${outcome.stderr.trim()}`);
					}
					if (outcome.code !== 0) notes.push(`Merge confirmed, but gh reported: ${outcome.stderr.trim().slice(-500)}`);
				}

				if (params.pullMain ?? true) {
					try {
						await commands.checked("git", ["fetch", "origin"]);
						const main = worktrees.find((entry) => entry.branch === "main");
						if (main) {
							assertIdle(jobs.values(), main.path);
							await commands.checked("git", ["pull", "--ff-only", "origin", "main"], { cwd: main.path });
						} else {
							await commands.checked("git", ["fetch", ".", "refs/remotes/origin/main:refs/heads/main"]);
						}
						notes.push("Updated local main from origin/main.");
					} catch (error) {
						notes.push(`Local main update failed: ${String(error)}`);
					}
				}
				if (!pr.isCrossRepository && !isProtected(pr.headRefName)) {
					try {
						if (await safeBranchTip(commands, pr.headRefName, targetHeadSha)) {
							if (target) {
								await removeWorktree(pi, { cwd: ctx.cwd, worktreePath: target.path, force: false, deleteBranch: false, signal });
								notes.push(`Removed ${target.path}.`);
							}
							if (deleteBranch) {
								await commands.checked("git", ["branch", "-D", "--", pr.headRefName]);
								notes.push(`Deleted local branch ${pr.headRefName}.`);
							}
						}
					} catch (error) {
						notes.push(`Local cleanup incomplete: ${String(error)}`);
					}
				}
				return result([`PR #${pr.number} merged.`, ...notes].join("\n"), { prNumber: pr.number, merged: true, notes });
			});
		},
	});
}
