import { type ChildProcess, spawn } from "node:child_process";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { StringEnum } from "@earendil-works/pi-ai";
import {
	type ExtensionAPI,
	type ExtensionContext,
	formatSize,
	truncateHead,
	truncateTail,
} from "@earendil-works/pi-coding-agent";
import { Box, Text } from "@earendil-works/pi-tui";
import { Type } from "typebox";
import { createMutex, createPrWatchState } from "./helpers.mjs";
import { registerPrDelivery, workerMetadata } from "./pr-delivery.ts";
import { registerPrWatch } from "./pr-watch.ts";
import {
	canonicalizePath,
	DEFAULT_BASE_REF,
	ensureWorktree,
	findRepoRoot,
	removeWorktree,
	sanitizeSegment,
	stripLeadingAt,
} from "./worktree.ts";

const WORKER_CHILD_ENV = "PI_ORCHESTRATE_WORKER_CHILD";
const DEFAULT_MODEL = "google/gemini-4-hydrogen";
const WORKER_RESULT_CUSTOM_TYPE = "worker-result";
const STATUS_KEY = "orchestrate-worker";
const KILL_GRACE_MS = 5000;
const SHUTDOWN_GRACE_MS = 2000;
const MAX_CAPTURE_BYTES = 2 * 1024 * 1024;
const INLINE_STDOUT_MAX_LINES = 250;
const INLINE_STDOUT_MAX_BYTES = 20 * 1024;
const INLINE_STDERR_MAX_LINES = 80;
const INLINE_STDERR_MAX_BYTES = 8 * 1024;
const SESSION_ID_PATTERN = /^[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?$/;

const THINKING_LEVELS = ["off", "minimal", "low", "medium", "high", "xhigh", "max"] as const;

type WorkerStatus = "running" | "completed" | "failed" | "killed" | "interrupted";

interface WorkerJob {
	jobId: string;
	issue?: string;
	branch?: string;
	model: string;
	thinking?: string;
	sessionId: string;
	worktreePath: string;
	pid?: number;
	status: WorkerStatus;
	startedAt: number;
	endedAt?: number;
	exitCode: number | null;
	terminationSignal: NodeJS.Signals | null;
	logFile: string;
	errorMessage?: string;
	resumedFrom?: string;
}

interface WorkerResultDetails {
	job: WorkerJob;
	durationMs: number;
	outputPreview: string;
	stdoutTruncated: boolean;
	stderrPresent: boolean;
	metadata?: Awaited<ReturnType<typeof workerMetadata>>;
}

interface ActiveWorker {
	child: ChildProcess;
	waitForClose: Promise<void>;
	killTimer?: ReturnType<typeof setTimeout>;
}

function getPiInvocation(args: string[]): { command: string; args: string[] } {
	const currentScript = process.argv[1];
	// Bun-compiled binaries expose an embedded virtual entry in argv[1] that fs.existsSync resolves.
	const isBunVirtualScript =
		currentScript !== undefined &&
		(currentScript.startsWith("/$bunfs/root/") || /^[A-Za-z]:[\\/]~BUN[\\/]root[\\/]/.test(currentScript));
	if (currentScript && !isBunVirtualScript && fs.existsSync(currentScript)) {
		return { command: process.execPath, args: [currentScript, ...args] };
	}

	const execName = path.basename(process.execPath).toLowerCase();
	const isGenericRuntime = /^(node|bun)(\.exe)?$/.test(execName);
	if (!isGenericRuntime) {
		return { command: process.execPath, args };
	}

	return { command: "pi", args };
}

function validateSessionId(sessionId: string): string {
	const trimmed = sessionId.trim();
	if (!SESSION_ID_PATTERN.test(trimmed)) {
		throw new Error(
			`Invalid sessionId "${sessionId}". Use letters, numbers, ".", "_", and "-", starting and ending with a letter or number.`,
		);
	}
	return trimmed;
}

function normalizeIssue(issue: number | string | undefined): string | undefined {
	if (issue === undefined) return undefined;
	const text = String(issue).trim().replace(/^#/, "");
	return text || undefined;
}

function formatDuration(ms: number): string {
	const totalSeconds = Math.max(0, ms / 1000);
	if (totalSeconds < 60) {
		return `${totalSeconds.toFixed(1)}s`;
	}
	const minutes = Math.floor(totalSeconds / 60);
	const seconds = Math.round(totalSeconds % 60);
	return `${minutes}m${seconds}s`;
}

function createLogFilePath(jobId: string): string {
	const logDir = path.join(os.tmpdir(), "pi-orchestrate-workers");
	fs.mkdirSync(logDir, { recursive: true });
	const safeJob = sanitizeSegment(jobId);
	const stamp = new Date().toISOString().replace(/[:.]/g, "-");
	return path.join(logDir, `${safeJob}-${stamp}.log`);
}

function createBoundedCapture(): {
	append: (chunk: string) => void;
	getText: () => string;
	wasCapped: () => boolean;
} {
	let text = "";
	let bytes = 0;
	let capped = false;

	return {
		append(chunk: string) {
			if (capped) return;
			const chunkBytes = Buffer.byteLength(chunk, "utf8");
			if (bytes + chunkBytes <= MAX_CAPTURE_BYTES) {
				text += chunk;
				bytes += chunkBytes;
				return;
			}
			const remaining = MAX_CAPTURE_BYTES - bytes;
			if (remaining > 0) {
				text += Buffer.from(chunk, "utf8").subarray(0, remaining).toString("utf8");
				bytes = MAX_CAPTURE_BYTES;
			}
			capped = true;
		},
		getText() {
			return text;
		},
		wasCapped() {
			return capped;
		},
	};
}

function formatMetadata(metadata?: WorkerResultDetails["metadata"]): string {
	return Object.entries(metadata ?? {})
		.filter(([, value]) => value !== undefined)
		.map(([key, value]) => `${key}=${value}`)
		.join(", ");
}

function formatWorkerCompletionMessage(
	job: WorkerJob,
	durationMs: number,
	stdoutText: string,
	stderrText: string,
	stdoutCapped: boolean,
): { content: string; details: WorkerResultDetails } {
	const statusParts: string[] = [];
	if (job.exitCode !== null) statusParts.push(`exit ${job.exitCode}`);
	if (job.terminationSignal) statusParts.push(`signal ${job.terminationSignal}`);
	statusParts.push(formatDuration(durationMs));

	const lines: string[] = [
		`Worker ${job.jobId} ${job.status} (${statusParts.join(", ")})`,
		`Model: ${job.model}`,
		`Session: ${job.sessionId}`,
	];
	if (job.branch) lines.push(`Branch: ${job.branch}`);
	lines.push(`Worktree: ${job.worktreePath}`);
	lines.push(`Log: ${job.logFile}`);
	if (job.errorMessage) lines.push(`Error: ${job.errorMessage}`);

	const trimmedStdout = stdoutText.trim();
	const stdoutTruncation = truncateHead(trimmedStdout, {
		maxLines: INLINE_STDOUT_MAX_LINES,
		maxBytes: INLINE_STDOUT_MAX_BYTES,
	});
	const stdoutTruncated = stdoutTruncation.truncated || stdoutCapped;

	lines.push("");
	lines.push("Output:");
	lines.push(stdoutTruncation.content || "(no output)");
	if (stdoutTruncated) {
		lines.push(
			`[Output truncated: ${stdoutTruncation.outputLines} of ${stdoutTruncation.totalLines} lines (${formatSize(stdoutTruncation.outputBytes)} of ${formatSize(stdoutTruncation.totalBytes)}). Full log: ${job.logFile}]`,
		);
	}

	const trimmedStderr = stderrText.trim();
	const showStderr = job.status !== "completed" && trimmedStderr.length > 0;
	if (showStderr) {
		const stderrTruncation = truncateTail(trimmedStderr, {
			maxLines: INLINE_STDERR_MAX_LINES,
			maxBytes: INLINE_STDERR_MAX_BYTES,
		});
		lines.push("");
		lines.push("Stderr:");
		lines.push(stderrTruncation.content);
		if (stderrTruncation.truncated) {
			lines.push(`[Stderr truncated. Full log: ${job.logFile}]`);
		}
	}

	const previewSource = trimmedStdout || trimmedStderr || job.errorMessage || "(no output)";
	const outputPreview = previewSource.split("\n").slice(0, 4).join("\n");

	return {
		content: lines.join("\n"),
		details: {
			job: { ...job },
			durationMs,
			outputPreview,
			stdoutTruncated,
			stderrPresent: trimmedStderr.length > 0,
		},
	};
}

function makeUniqueJobId(base: string, existing: Map<string, WorkerJob>): string {
	if (!existing.has(base)) return base;
	let suffix = 2;
	while (existing.has(`${base}-${suffix}`)) {
		suffix++;
	}
	return `${base}-${suffix}`;
}

function nextResumeJobId(baseJobId: string, existing: Map<string, WorkerJob>): string {
	const roundMatch = baseJobId.match(/^(.*)-r(\d+)$/);
	if (roundMatch) {
		const prefix = roundMatch[1];
		let round = Number(roundMatch[2]) + 1;
		while (existing.has(`${prefix}-r${round}`)) {
			round++;
		}
		return `${prefix}-r${round}`;
	}
	return makeUniqueJobId(`${baseJobId}-r2`, existing);
}

const DispatchWorkerParams = Type.Object({
	prompt: Type.String({ description: "Filled worker brief passed to pi -p via stdin" }),
	branch: Type.Optional(
		Type.String({
			description: "Git branch name for the worker worktree, e.g. 12-add-feature. Required when creating a new worktree.",
		}),
	),
	issue: Type.Optional(
		Type.Union([Type.Integer(), Type.String()], {
			description: "Optional issue number or identifier used for default jobId and sessionId",
		}),
	),
	jobId: Type.Optional(Type.String({ description: "Optional unique worker job ID (auto-generated if omitted)" })),
	model: Type.Optional(
		Type.String({
			description: 'Pi --model value. Default: "google/gemini-4-hydrogen". Use "openai/gpt-6.2-sol" for complex work.',
		}),
	),
	thinking: Type.Optional(
		StringEnum(THINKING_LEVELS, {
			description: "Optional Pi --thinking level",
		}),
	),
	worktreePath: Type.Optional(
		Type.String({
			description: "Optional worktree path. Defaults to ../<repo>-worktrees/<branch> and is created from baseRef if absent.",
		}),
	),
	baseRef: Type.Optional(
		Type.String({
			description: 'Git ref to branch from when creating a new worktree. Default: "origin/main".',
		}),
	),
	sessionId: Type.Optional(
		Type.String({
			description:
				'Optional deterministic Pi --session-id (letters, numbers, ".", "_", "-"; starts and ends with a letter or number).',
		}),
	),
	tools: Type.Optional(
		Type.String({
			description: "Optional Pi --tools value (e.g. read,grep,find,ls for read-only work)",
		}),
	),
});

const ResumeWorkerParams = Type.Object({
	message: Type.String({ description: "Follow-up or defect brief passed via stdin to the resumed worker session" }),
	jobId: Type.Optional(
		Type.String({
			description: "Previous worker jobId to resume (provides sessionId, worktreePath, and branch automatically)",
		}),
	),
	sessionId: Type.Optional(
		Type.String({
			description: "Existing Pi session ID or session file path to resume (required if jobId is not known)",
		}),
	),
	worktreePath: Type.Optional(
		Type.String({
			description: "Worktree directory path for the resumed worker (optional if jobId is known)",
		}),
	),
	model: Type.Optional(Type.String({ description: "Optional Pi --model override" })),
	thinking: Type.Optional(
		StringEnum(THINKING_LEVELS, {
			description: "Optional Pi --thinking override",
		}),
	),
	newJobId: Type.Optional(Type.String({ description: "Optional job ID for this resumed run" })),
});

const ListWorkersParams = Type.Object({
	includeFinished: Type.Optional(
		Type.Boolean({
			description: "Include completed, failed, killed, and interrupted workers from this session. Default: true.",
		}),
	),
});

const KillWorkerParams = Type.Object({
	jobId: Type.String({ description: "Job ID of the running worker to terminate" }),
});

const CleanupWorktreeParams = Type.Object({
	worktreePath: Type.Optional(
		Type.String({
			description: "Path to the git worktree to remove (optional if jobId is provided)",
		}),
	),
	jobId: Type.Optional(
		Type.String({
			description: "Worker job ID whose git worktree should be removed",
		}),
	),
	force: Type.Optional(
		Type.Boolean({
			description: "Pass --force to git worktree remove (and -D if deleteBranch is true). Default: false.",
		}),
	),
	deleteBranch: Type.Optional(
		Type.Boolean({
			description: "Also delete the worktree's local branch after removing the worktree. Default: false.",
		}),
	),
});

export default function (pi: ExtensionAPI) {
	if (process.env[WORKER_CHILD_ENV] === "1") {
		return;
	}

	const jobs = new Map<string, WorkerJob>();
	const activeWorkers = new Map<string, ActiveWorker>();
	const killedByUser = new Set<string>();
	const withWorktreeLock = createMutex();
	const prWatchState = createPrWatchState();
	const stopPrWatches = registerPrWatch(pi, prWatchState);
	registerPrDelivery(pi, jobs, withWorktreeLock, prWatchState);
	const metadataTasks = new Set<Promise<void>>();
	const metadataController = new AbortController();
	let activeUiContext: ExtensionContext | undefined;
	let isShuttingDown = false;
	let workerSequence = 0;

	const updateStatusBar = (ctx?: ExtensionContext) => {
		const targetCtx = ctx ?? activeUiContext;
		if (!targetCtx?.hasUI) return;
		const runningCount = activeWorkers.size;
		if (runningCount === 0) {
			targetCtx.ui.setStatus(STATUS_KEY, undefined);
			return;
		}
		const label = runningCount === 1 ? "1 worker running" : `${runningCount} workers running`;
		targetCtx.ui.setStatus(STATUS_KEY, targetCtx.ui.theme.fg("accent", `workers: ${label}`));
	};

	const findRunningWorkerInWorktree = (worktreePath: string): WorkerJob | undefined => {
		const target = canonicalizePath(worktreePath);
		for (const jobId of activeWorkers.keys()) {
			const job = jobs.get(jobId);
			if (job && canonicalizePath(job.worktreePath) === target) {
				return job;
			}
		}
		return undefined;
	};

	const findRunningWorkerWithSession = (sessionId: string): WorkerJob | undefined => {
		for (const jobId of activeWorkers.keys()) {
			const job = jobs.get(jobId);
			if (job && job.sessionId === sessionId) {
				return job;
			}
		}
		return undefined;
	};

	const reconstructHistory = (ctx: ExtensionContext) => {
		for (const entry of ctx.sessionManager.getBranch()) {
			if (entry.type === "message" && entry.message.role === "toolResult") {
				const toolName = entry.message.toolName;
				if (toolName !== "dispatch_worker" && toolName !== "resume_worker" && toolName !== "kill_worker") {
					continue;
				}
				const details = entry.message.details as { job?: WorkerJob } | undefined;
				const recorded = details?.job;
				if (!recorded || activeWorkers.has(recorded.jobId)) continue;
				const status: WorkerStatus = recorded.status === "running" ? "interrupted" : recorded.status;
				jobs.set(recorded.jobId, { ...recorded, status });
				continue;
			}

			if (entry.type === "custom_message" && entry.customType === WORKER_RESULT_CUSTOM_TYPE) {
				const details = entry.details as WorkerResultDetails | undefined;
				const recorded = details?.job;
				if (!recorded || activeWorkers.has(recorded.jobId)) continue;
				jobs.set(recorded.jobId, { ...recorded });
			}
		}
	};

	const terminateWorker = async (jobId: string, graceMs: number): Promise<void> => {
		const active = activeWorkers.get(jobId);
		if (!active) return;

		const { child, waitForClose } = active;
		if (child.exitCode !== null || child.signalCode !== null) {
			await waitForClose;
			return;
		}

		if (!active.killTimer) {
			child.kill("SIGTERM");
			const timer = setTimeout(() => {
				if (child.exitCode === null && child.signalCode === null) {
					child.kill("SIGKILL");
				}
			}, graceMs);
			timer.unref();
			active.killTimer = timer;
		}

		await waitForClose;
	};

	const spawnWorkerProcess = (
		job: WorkerJob,
		piArgs: string[],
		stdinText: string,
		ctx: ExtensionContext,
	): void => {
		const invocation = getPiInvocation(piArgs);
		const logStream = fs.createWriteStream(job.logFile, { encoding: "utf8", mode: 0o600 });
		const stdoutCapture = createBoundedCapture();
		const stderrCapture = createBoundedCapture();

		logStream.write(
			`# jobId=${job.jobId} sessionId=${job.sessionId} model=${job.model} cwd=${job.worktreePath}\n`,
		);
		logStream.write(`# startedAt=${new Date(job.startedAt).toISOString()}\n\n`);

		let child: ChildProcess;
		try {
			child = spawn(invocation.command, invocation.args, {
				cwd: job.worktreePath,
				shell: false,
				stdio: ["pipe", "pipe", "pipe"],
				env: {
					...process.env,
					[WORKER_CHILD_ENV]: "1",
				},
			});
		} catch (error) {
			logStream.end();
			const message = error instanceof Error ? error.message : String(error);
			throw new Error(`Failed to spawn Pi worker: ${message}`);
		}

		job.pid = child.pid;
		jobs.set(job.jobId, job);

		let resolveClose!: () => void;
		const waitForClose = new Promise<void>((resolve) => {
			resolveClose = resolve;
		});
		const active: ActiveWorker = { child, waitForClose };
		activeWorkers.set(job.jobId, active);
		activeUiContext = ctx;
		updateStatusBar(ctx);

		let settled = false;
		const finalize = (
			code: number | null,
			terminationSignal: NodeJS.Signals | null,
			spawnError?: Error,
		) => {
			if (settled) return;
			settled = true;

			if (active.killTimer) {
				clearTimeout(active.killTimer);
				active.killTimer = undefined;
			}
			activeWorkers.delete(job.jobId);

			job.endedAt = Date.now();
			job.exitCode = code;
			job.terminationSignal = terminationSignal;

			const wasKilled = killedByUser.delete(job.jobId);
			if (wasKilled) {
				job.status = "killed";
			} else if (spawnError) {
				job.status = "failed";
				job.errorMessage = spawnError.message;
			} else if (terminationSignal) {
				job.status = "failed";
				job.errorMessage = `Worker terminated by signal ${terminationSignal}`;
			} else if (code !== 0) {
				job.status = "failed";
				job.errorMessage = `Worker exited with code ${code}`;
			} else {
				job.status = "completed";
			}

			logStream.write(
				`\n\n# finishedAt=${new Date(job.endedAt).toISOString()} status=${job.status} exitCode=${String(code)} signal=${String(terminationSignal)}\n`,
			);
			logStream.end();

			updateStatusBar();
			resolveClose();

			if (isShuttingDown || wasKilled) {
				return;
			}

			const durationMs = job.endedAt - job.startedAt;
			const formatted = formatWorkerCompletionMessage(
				job,
				durationMs,
				stdoutCapture.getText(),
				stderrCapture.getText(),
				stdoutCapture.wasCapped(),
			);

			const notifyCompletion = async () => {
				const metadata = await workerMetadata(pi, job, metadataController.signal).catch(() => ({}));
				if (isShuttingDown) return;
				const summary = formatMetadata(metadata);
				const content = summary ? `Worker metadata: ${summary}\n\n${formatted.content}` : formatted.content;
				pi.sendMessage(
					{
						customType: WORKER_RESULT_CUSTOM_TYPE,
						content,
						display: true,
						details: { ...formatted.details, metadata },
					},
					{ triggerTurn: true, deliverAs: "followUp" },
				);
			};
			const task = notifyCompletion();
			metadataTasks.add(task);
			void task.then(() => metadataTasks.delete(task), () => metadataTasks.delete(task));
		};

		child.stdout?.on("data", (chunk: Buffer) => {
			const text = chunk.toString("utf8");
			stdoutCapture.append(text);
			logStream.write(text);
		});

		child.stderr?.on("data", (chunk: Buffer) => {
			const text = chunk.toString("utf8");
			stderrCapture.append(text);
			logStream.write(`[stderr] ${text}`);
		});

		child.on("error", (error) => {
			finalize(null, null, error);
		});

		child.on("close", (code, terminationSignal) => {
			finalize(code, terminationSignal);
		});

		child.stdin?.on("error", () => {
			// Ignore EPIPE if the child exits before reading stdin.
		});
		child.stdin?.end(stdinText, "utf8");
	};

	pi.on("session_start", (_event, ctx) => {
		isShuttingDown = false;
		activeUiContext = ctx;
		reconstructHistory(ctx);
		updateStatusBar(ctx);
	});

	pi.on("session_tree", (_event, ctx) => {
		activeUiContext = ctx;
		reconstructHistory(ctx);
		updateStatusBar(ctx);
	});

	pi.on("session_shutdown", async (_event, ctx) => {
		isShuttingDown = true;
		if (ctx.hasUI) {
			ctx.ui.setStatus(STATUS_KEY, undefined);
		}
		const runningIds = Array.from(activeWorkers.keys());
		for (const jobId of runningIds) {
			killedByUser.add(jobId);
		}
		metadataController.abort();
		await Promise.all([
			stopPrWatches(),
			Promise.allSettled(metadataTasks),
			...runningIds.map((jobId) => terminateWorker(jobId, SHUTDOWN_GRACE_MS)),
		]);
	});

	pi.registerMessageRenderer(WORKER_RESULT_CUSTOM_TYPE, (message, { expanded, outputPad }, theme) => {
		const details = message.details as WorkerResultDetails | undefined;
		if (!details) {
			const box = new Box(outputPad, 1, (t) => theme.bg("customMessageBg", t));
			box.addChild(new Text(String(message.content), 0, 0));
			return box;
		}

		const { job, durationMs, outputPreview } = details;
		const succeeded = job.status === "completed";
		const icon = succeeded ? theme.fg("success", "✓") : theme.fg("error", "✗");
		const header =
			`${icon} ${theme.fg("toolTitle", theme.bold(`worker ${job.jobId}`))} ` +
			`${theme.fg(succeeded ? "success" : "error", job.status)} ` +
			`${theme.fg("muted", `(${formatDuration(durationMs)})`)} ` +
			`${theme.fg("dim", `${job.model} [${job.sessionId}]`)}`;

		let body = header;
		if (expanded) {
			body += `\n\n${String(message.content)}`;
		} else {
			if (job.errorMessage) {
				body += `\n${theme.fg("error", job.errorMessage)}`;
			}
			const summary = formatMetadata(details.metadata);
			if (summary) body += `\n${theme.fg("dim", summary)}`;
			body += `\n${theme.fg("toolOutput", outputPreview)}`;
			body += `\n${theme.fg("dim", `Log: ${job.logFile}`)}`;
		}

		const box = new Box(outputPad, 1, (t) => theme.bg("customMessageBg", t));
		box.addChild(new Text(body, 0, 0));
		return box;
	});

	pi.registerTool({
		name: "dispatch_worker",
		label: "Dispatch Worker",
		description:
			"Non-blocking worker dispatch in an isolated git worktree. Spawns `pi -p --model <model> --session-id <sessionId>`, returns immediately with job metadata, and automatically wakes up this session with a `worker-result` message when the worker exits.",
		promptSnippet: "Dispatch a non-blocking Pi worker in an isolated git worktree and wake up on completion",
		promptGuidelines: [
			"Use dispatch_worker to launch isolated implementer workers asynchronously; after dispatching, end your turn or continue independent work instead of polling.",
			"Only run parallel dispatch_worker jobs on disjoint files, each in its own branch and worktree.",
		],
		parameters: DispatchWorkerParams,

		async execute(_toolCallId, params, signal, _onUpdate, ctx) {
			return withWorktreeLock(async () => {
				const prompt = params.prompt.trim();
				if (!prompt) {
					throw new Error("prompt must not be empty.");
				}

				const issue = normalizeIssue(params.issue);
				const model = params.model?.trim() || DEFAULT_MODEL;
				const thinking = params.thinking;
				const tools = params.tools?.trim() || undefined;

				const worktree = await ensureWorktree(pi, {
					cwd: ctx.cwd,
					branch: params.branch,
					worktreePath: params.worktreePath,
					baseRef: params.baseRef ?? DEFAULT_BASE_REF,
					signal,
				});

				const existingInWorktree = findRunningWorkerInWorktree(worktree.worktreePath);
				if (existingInWorktree) {
					throw new Error(
						`Worker "${existingInWorktree.jobId}" is already running in worktree ${worktree.worktreePath}.`,
					);
				}

				const repoName = sanitizeSegment(path.basename(worktree.repoRoot));
				let jobId: string;
				if (params.jobId?.trim()) {
					jobId = params.jobId.trim();
					if (jobs.has(jobId)) {
						throw new Error(`Worker jobId "${jobId}" already exists. Choose a unique jobId or omit it.`);
					}
				} else if (issue) {
					jobId = makeUniqueJobId(`issue-${issue}-r1`, jobs);
				} else {
					workerSequence++;
					const label = worktree.branch ? sanitizeSegment(worktree.branch) : `worker-${workerSequence}`;
					jobId = makeUniqueJobId(label, jobs);
				}

				const defaultSessionBase = issue ? `${repoName}-issue-${issue}-r1` : `${repoName}-${jobId}`;
				const sessionId = params.sessionId?.trim()
					? validateSessionId(params.sessionId)
					: validateSessionId(sanitizeSegment(defaultSessionBase));

				const existingWithSession = findRunningWorkerWithSession(sessionId);
				if (existingWithSession) {
					throw new Error(`Worker "${existingWithSession.jobId}" is already running with sessionId "${sessionId}".`);
				}

				const piArgs = ["-p", "--model", model, "--session-id", sessionId];
				if (thinking) piArgs.push("--thinking", thinking);
				if (tools) piArgs.push("--tools", tools);

				const job: WorkerJob = {
					jobId,
					issue,
					branch: worktree.branch,
					model,
					thinking,
					sessionId,
					worktreePath: worktree.worktreePath,
					status: "running",
					startedAt: Date.now(),
					exitCode: null,
					terminationSignal: null,
					logFile: createLogFilePath(jobId),
				};

				spawnWorkerProcess(job, piArgs, prompt, ctx);

				const summaryLines = [
					`Dispatched worker ${job.jobId} (status: running, pid: ${job.pid ?? "unknown"})`,
					`Model: ${job.model}${job.thinking ? ` (thinking: ${job.thinking})` : ""}`,
					`Session: ${job.sessionId}`,
					...(job.branch ? [`Branch: ${job.branch}`] : []),
					`Worktree: ${job.worktreePath}${worktree.created ? " (created)" : " (reused)"}`,
					`Log: ${job.logFile}`,
					"A worker-result message will wake up this session automatically when the worker finishes.",
				];

				return {
					content: [{ type: "text", text: summaryLines.join("\n") }],
					details: { job: { ...job }, worktreeCreated: worktree.created },
				};
			});
		},

		renderCall(args, theme) {
			const target = args.jobId || (args.issue !== undefined ? `issue-${args.issue}` : args.branch || "worker");
			const model = args.model || DEFAULT_MODEL;
			return new Text(
				`${theme.fg("toolTitle", theme.bold("dispatch_worker "))}${theme.fg("accent", String(target))} ${theme.fg("dim", model)}`,
				0,
				0,
			);
		},

		renderResult(result, { expanded }, theme) {
			const details = result.details as { job?: WorkerJob; worktreeCreated?: boolean } | undefined;
			const job = details?.job;
			if (!job) {
				const first = result.content[0];
				return new Text(first?.type === "text" ? first.text : "", 0, 0);
			}
			let text =
				`${theme.fg("accent", "▶")} ${theme.fg("toolTitle", job.jobId)} ` +
				`${theme.fg("muted", `pid ${job.pid ?? "?"}`)} ${theme.fg("dim", `[${job.sessionId}]`)}`;
			if (expanded) {
				text += `\n${theme.fg("dim", `worktree: ${job.worktreePath}`)}`;
				text += `\n${theme.fg("dim", `log: ${job.logFile}`)}`;
			}
			return new Text(text, 0, 0);
		},
	});

	pi.registerTool({
		name: "resume_worker",
		label: "Resume Worker",
		description:
			"Non-blocking rework dispatch that resumes an existing Pi worker session (`pi --session <sessionId> -p`) in its worktree and automatically wakes up this session with a `worker-result` message when finished.",
		promptSnippet: "Resume a previous Pi worker session asynchronously with follow-up or defect instructions",
		promptGuidelines: [
			"Use resume_worker for rework when the worker's prior context is still small; otherwise use dispatch_worker with a fresh sessionId.",
		],
		parameters: ResumeWorkerParams,

		async execute(_toolCallId, params, _signal, _onUpdate, ctx) {
			return withWorktreeLock(async () => {
				const message = params.message.trim();
				if (!message) {
					throw new Error("message must not be empty.");
				}

				const priorJob = params.jobId?.trim() ? jobs.get(params.jobId.trim()) : undefined;
				if (params.jobId?.trim() && !priorJob && !params.sessionId?.trim()) {
					throw new Error(
						`Unknown jobId "${params.jobId}". Provide sessionId and worktreePath directly to resume a session from outside this runtime.`,
					);
				}

				const sessionId = params.sessionId?.trim() || priorJob?.sessionId;
				if (!sessionId) {
					throw new Error("Provide jobId or sessionId to identify the worker session to resume.");
				}

				const rawWorktreePath = params.worktreePath?.trim()
					? path.resolve(ctx.cwd, stripLeadingAt(params.worktreePath.trim()))
					: priorJob?.worktreePath;
				if (!rawWorktreePath) {
					throw new Error("Provide worktreePath (or a known jobId) for the resumed worker.");
				}
				if (!fs.existsSync(rawWorktreePath) || !fs.statSync(rawWorktreePath).isDirectory()) {
					throw new Error(`Worktree directory does not exist: ${rawWorktreePath}`);
				}

				const worktreePath = canonicalizePath(rawWorktreePath);
				const existingInWorktree = findRunningWorkerInWorktree(worktreePath);
				if (existingInWorktree) {
					throw new Error(`Worker "${existingInWorktree.jobId}" is already running in worktree ${worktreePath}.`);
				}

				const existingWithSession = findRunningWorkerWithSession(sessionId);
				if (existingWithSession) {
					throw new Error(`Worker "${existingWithSession.jobId}" is already running with sessionId "${sessionId}".`);
				}

				let jobId: string;
				if (params.newJobId?.trim()) {
					jobId = params.newJobId.trim();
					if (jobs.has(jobId)) {
						throw new Error(`Worker jobId "${jobId}" already exists. Choose a unique newJobId or omit it.`);
					}
				} else if (priorJob) {
					jobId = nextResumeJobId(priorJob.jobId, jobs);
				} else {
					workerSequence++;
					jobId = makeUniqueJobId(`resume-${sanitizeSegment(sessionId)}-${workerSequence}`, jobs);
				}

				const modelOverride = params.model?.trim() || undefined;
				const thinking = params.thinking;
				const piArgs = ["--session", sessionId, "-p"];
				if (modelOverride) piArgs.push("--model", modelOverride);
				if (thinking) piArgs.push("--thinking", thinking);

				const job: WorkerJob = {
					jobId,
					issue: priorJob?.issue,
					branch: priorJob?.branch,
					model: modelOverride ?? priorJob?.model ?? "(session default)",
					thinking: thinking ?? priorJob?.thinking,
					sessionId,
					worktreePath,
					status: "running",
					startedAt: Date.now(),
					exitCode: null,
					terminationSignal: null,
					logFile: createLogFilePath(jobId),
					resumedFrom: priorJob?.jobId,
				};

				spawnWorkerProcess(job, piArgs, message, ctx);

				const summaryLines = [
					`Resumed worker ${job.jobId} (status: running, pid: ${job.pid ?? "unknown"})`,
					`Session: ${job.sessionId}`,
					`Model: ${job.model}${job.thinking ? ` (thinking: ${job.thinking})` : ""}`,
					...(job.branch ? [`Branch: ${job.branch}`] : []),
					`Worktree: ${job.worktreePath}`,
					`Log: ${job.logFile}`,
					"A worker-result message will wake up this session automatically when the worker finishes.",
				];

				return {
					content: [{ type: "text", text: summaryLines.join("\n") }],
					details: { job: { ...job } },
				};
			});
		},

		renderCall(args, theme) {
			const target = args.jobId || args.sessionId || "worker";
			return new Text(
				`${theme.fg("toolTitle", theme.bold("resume_worker "))}${theme.fg("accent", String(target))}`,
				0,
				0,
			);
		},

		renderResult(result, { expanded }, theme) {
			const details = result.details as { job?: WorkerJob } | undefined;
			const job = details?.job;
			if (!job) {
				const first = result.content[0];
				return new Text(first?.type === "text" ? first.text : "", 0, 0);
			}
			let text =
				`${theme.fg("accent", "▶")} ${theme.fg("toolTitle", job.jobId)} ` +
				`${theme.fg("muted", `resumed pid ${job.pid ?? "?"}`)} ${theme.fg("dim", `[${job.sessionId}]`)}`;
			if (expanded) {
				text += `\n${theme.fg("dim", `worktree: ${job.worktreePath}`)}`;
				text += `\n${theme.fg("dim", `log: ${job.logFile}`)}`;
			}
			return new Text(text, 0, 0);
		},
	});

	pi.registerTool({
		name: "list_workers",
		label: "List Workers",
		description: "List active and recently finished worker jobs tracked in this session.",
		promptSnippet: "Inspect active and finished orchestrate worker jobs",
		parameters: ListWorkersParams,

		async execute(_toolCallId, params) {
			const includeFinished = params.includeFinished ?? true;
			const allJobs = Array.from(jobs.values()).filter(
				(job) => includeFinished || job.status === "running",
			);

			if (allJobs.length === 0) {
				return {
					content: [{ type: "text", text: includeFinished ? "No workers recorded in this session." : "No running workers." }],
					details: { jobs: [] as WorkerJob[] },
				};
			}

			const now = Date.now();
			const lines = allJobs.map((job) => {
				const elapsed = formatDuration((job.endedAt ?? now) - job.startedAt);
				const pidPart = job.pid !== undefined ? `pid=${job.pid}` : "pid=-";
				const exitPart = job.exitCode !== null ? ` exit=${job.exitCode}` : "";
				const branchPart = job.branch ? ` branch=${job.branch}` : "";
				return `- ${job.jobId}: ${job.status} (${elapsed}, ${pidPart}${exitPart}) model=${job.model} session=${job.sessionId}${branchPart} worktree=${job.worktreePath} log=${job.logFile}`;
			});

			return {
				content: [{ type: "text", text: lines.join("\n") }],
				details: { jobs: allJobs.map((job) => ({ ...job })) },
			};
		},
	});

	pi.registerTool({
		name: "kill_worker",
		label: "Kill Worker",
		description:
			"Terminate a running worker process (SIGTERM, escalating to SIGKILL after 5 seconds). Does not delete the git worktree; use cleanup_worktree explicitly when ready.",
		promptSnippet: "Terminate a running Pi worker process without removing its worktree",
		parameters: KillWorkerParams,

		async execute(_toolCallId, params) {
			const jobId = params.jobId.trim();
			const job = jobs.get(jobId);
			if (!activeWorkers.has(jobId)) {
				const suffix = job ? ` (current status: ${job.status})` : "";
				throw new Error(`Worker "${jobId}" is not running${suffix}.`);
			}

			killedByUser.add(jobId);
			await terminateWorker(jobId, KILL_GRACE_MS);

			const updated = jobs.get(jobId)!;
			const durationMs = (updated.endedAt ?? Date.now()) - updated.startedAt;
			const text = [
				`Killed worker ${updated.jobId} (pid: ${updated.pid ?? "unknown"}, duration: ${formatDuration(durationMs)})`,
				`Session: ${updated.sessionId}`,
				`Worktree preserved: ${updated.worktreePath}`,
				`Log: ${updated.logFile}`,
			].join("\n");

			return {
				content: [{ type: "text", text }],
				details: { job: { ...updated } },
			};
		},
	});

	pi.registerTool({
		name: "cleanup_worktree",
		label: "Cleanup Worktree",
		description:
			"Explicitly remove a linked git worktree (and optionally its local branch) after its commits are pushed or merged. Refuses to remove the main worktree or any worktree with a running worker.",
		promptSnippet: "Remove a finished worker's git worktree after its commits are pushed or merged",
		promptGuidelines: [
			"Use cleanup_worktree only after a worker's commits are pushed or merged (or intentionally discarded).",
		],
		parameters: CleanupWorktreeParams,

		async execute(_toolCallId, params, signal, _onUpdate, ctx) {
			return withWorktreeLock(async () => {
				const job = params.jobId?.trim() ? jobs.get(params.jobId.trim()) : undefined;
				if (params.jobId?.trim() && !job && !params.worktreePath?.trim()) {
					throw new Error(`Unknown jobId "${params.jobId}". Provide worktreePath directly.`);
				}

				const rawPath = params.worktreePath?.trim() || job?.worktreePath;
				if (!rawPath) {
					throw new Error("Provide worktreePath or a known jobId.");
				}

				const resolved = canonicalizePath(path.resolve(ctx.cwd, stripLeadingAt(rawPath)));
				const running = findRunningWorkerInWorktree(resolved);
				if (running) {
					throw new Error(
						`Worker "${running.jobId}" is still running in ${resolved}. Call kill_worker first.`,
					);
				}

				const repoRoot = await findRepoRoot(pi, ctx.cwd, signal);
				const result = await removeWorktree(pi, {
					cwd: repoRoot,
					worktreePath: resolved,
					force: params.force ?? false,
					deleteBranch: params.deleteBranch ?? false,
					knownBranch: job?.branch,
					signal,
				});

				const lines = [`Removed worktree: ${result.worktreePath}`];
				if (result.deletedBranch) {
					lines.push(`Deleted local branch: ${result.deletedBranch}`);
				} else if (result.branchNote) {
					lines.push(result.branchNote);
				}

				return {
					content: [{ type: "text", text: lines.join("\n") }],
					details: result,
				};
			});
		},
	});
}
