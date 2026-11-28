import * as fs from "node:fs";
import * as path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export const DEFAULT_BASE_REF = "origin/main";

export interface WorktreeEntry {
	path: string;
	branch?: string;
	isMain: boolean;
}

export interface EnsureWorktreeOptions {
	cwd: string;
	branch?: string;
	worktreePath?: string;
	baseRef?: string;
	signal?: AbortSignal;
}

export interface EnsureWorktreeResult {
	worktreePath: string;
	branch?: string;
	repoRoot: string;
	created: boolean;
}

export interface RemoveWorktreeOptions {
	cwd: string;
	worktreePath: string;
	force: boolean;
	deleteBranch: boolean;
	knownBranch?: string;
	signal?: AbortSignal;
}

export interface RemoveWorktreeResult {
	worktreePath: string;
	deletedBranch?: string;
	branchNote?: string;
}

export function stripLeadingAt(rawPath: string): string {
	return rawPath.startsWith("@") ? rawPath.slice(1) : rawPath;
}

export function canonicalizePath(targetPath: string): string {
	const resolved = path.resolve(targetPath);
	try {
		return fs.realpathSync(resolved);
	} catch {
		const parent = path.dirname(resolved);
		try {
			return path.join(fs.realpathSync(parent), path.basename(resolved));
		} catch {
			return resolved;
		}
	}
}

export function sanitizeSegment(raw: string): string {
	const replaced = raw.trim().replace(/[^A-Za-z0-9._-]+/g, "-");
	const trimmed = replaced.replace(/^[^A-Za-z0-9]+|[^A-Za-z0-9]+$/g, "");
	return trimmed || "worker";
}

async function runGit(
	pi: ExtensionAPI,
	args: string[],
	cwd: string,
	signal?: AbortSignal,
): Promise<{ stdout: string; stderr: string; code: number }> {
	const result = await pi.exec("git", args, { cwd, signal, timeout: 30_000 });
	return {
		stdout: result.stdout.trim(),
		stderr: result.stderr.trim(),
		code: result.code,
	};
}

export async function findRepoRoot(pi: ExtensionAPI, cwd: string, signal?: AbortSignal): Promise<string> {
	const result = await runGit(pi, ["rev-parse", "--show-toplevel"], cwd, signal);
	if (result.code !== 0 || !result.stdout) {
		throw new Error(`Not inside a git repository (${cwd}): ${result.stderr || "git rev-parse failed"}`);
	}
	return canonicalizePath(result.stdout);
}

export async function listWorktrees(
	pi: ExtensionAPI,
	cwd: string,
	signal?: AbortSignal,
): Promise<WorktreeEntry[]> {
	const result = await runGit(pi, ["worktree", "list", "--porcelain"], cwd, signal);
	if (result.code !== 0) {
		throw new Error(`Failed to list git worktrees: ${result.stderr || `exit ${result.code}`}`);
	}

	const entries: WorktreeEntry[] = [];
	let currentPath: string | undefined;
	let currentBranch: string | undefined;

	const flush = () => {
		if (!currentPath) return;
		entries.push({
			path: canonicalizePath(currentPath),
			branch: currentBranch,
			isMain: entries.length === 0,
		});
		currentPath = undefined;
		currentBranch = undefined;
	};

	for (const rawLine of result.stdout.split("\n")) {
		const line = rawLine.trim();
		if (!line) {
			flush();
			continue;
		}
		if (line.startsWith("worktree ")) {
			flush();
			currentPath = line.slice("worktree ".length).trim();
		} else if (line.startsWith("branch refs/heads/")) {
			currentBranch = line.slice("branch refs/heads/".length).trim();
		}
	}
	flush();

	return entries;
}

export async function ensureWorktree(
	pi: ExtensionAPI,
	options: EnsureWorktreeOptions,
): Promise<EnsureWorktreeResult> {
	const repoRoot = await findRepoRoot(pi, options.cwd, options.signal);
	const repoName = path.basename(repoRoot);
	const branch = options.branch?.trim() || undefined;
	const baseRef = options.baseRef?.trim() || DEFAULT_BASE_REF;

	let resolvedPath: string;
	if (options.worktreePath?.trim()) {
		resolvedPath = path.resolve(options.cwd, stripLeadingAt(options.worktreePath.trim()));
	} else {
		if (!branch) {
			throw new Error("Provide either branch or an existing worktreePath.");
		}
		const folderName = sanitizeSegment(branch);
		resolvedPath = path.resolve(repoRoot, "..", `${repoName}-worktrees`, folderName);
	}

	if (fs.existsSync(resolvedPath)) {
		const insideCheck = await runGit(pi, ["rev-parse", "--is-inside-work-tree"], resolvedPath, options.signal);
		if (insideCheck.code !== 0 || insideCheck.stdout !== "true") {
			throw new Error(`Path exists but is not a git worktree: ${resolvedPath}`);
		}

		const branchResult = await runGit(pi, ["branch", "--show-current"], resolvedPath, options.signal);
		const currentBranch = branchResult.stdout || undefined;
		if (branch && currentBranch && currentBranch !== branch) {
			throw new Error(
				`Existing worktree at ${resolvedPath} is on branch "${currentBranch}", expected "${branch}".`,
			);
		}

		return {
			worktreePath: canonicalizePath(resolvedPath),
			branch: currentBranch ?? branch,
			repoRoot,
			created: false,
		};
	}

	if (!branch) {
		throw new Error(`Worktree path does not exist (${resolvedPath}); provide branch to create it.`);
	}

	fs.mkdirSync(path.dirname(resolvedPath), { recursive: true });

	const branchExists = await runGit(
		pi,
		["show-ref", "--verify", "--quiet", `refs/heads/${branch}`],
		repoRoot,
		options.signal,
	);

	if (branchExists.code === 0) {
		const addExisting = await runGit(pi, ["worktree", "add", resolvedPath, branch], repoRoot, options.signal);
		if (addExisting.code !== 0) {
			throw new Error(
				`Failed to attach worktree for existing branch "${branch}": ${addExisting.stderr || `exit ${addExisting.code}`}`,
			);
		}
	} else {
		const baseCheck = await runGit(
			pi,
			["rev-parse", "--verify", "--quiet", `${baseRef}^{commit}`],
			repoRoot,
			options.signal,
		);
		if (baseCheck.code !== 0) {
			throw new Error(
				`Base ref "${baseRef}" was not found. Run git fetch or pass an explicit baseRef.`,
			);
		}

		const addNew = await runGit(
			pi,
			["worktree", "add", "-b", branch, resolvedPath, baseRef],
			repoRoot,
			options.signal,
		);
		if (addNew.code !== 0) {
			throw new Error(
				`Failed to create worktree for branch "${branch}" from "${baseRef}": ${addNew.stderr || `exit ${addNew.code}`}`,
			);
		}
	}

	return {
		worktreePath: canonicalizePath(resolvedPath),
		branch,
		repoRoot,
		created: true,
	};
}

export async function removeWorktree(
	pi: ExtensionAPI,
	options: RemoveWorktreeOptions,
): Promise<RemoveWorktreeResult> {
	const repoRoot = await findRepoRoot(pi, options.cwd, options.signal);
	const targetPath = canonicalizePath(path.resolve(options.cwd, stripLeadingAt(options.worktreePath)));
	const currentCwd = canonicalizePath(options.cwd);
	const worktrees = await listWorktrees(pi, repoRoot, options.signal);
	const matched = worktrees.find((entry) => entry.path === targetPath);

	if (!matched) {
		throw new Error(`Path is not a registered git worktree: ${targetPath}`);
	}
	if (matched.isMain) {
		throw new Error(`Refusing to remove the main repository worktree: ${targetPath}`);
	}
	if (currentCwd === targetPath || currentCwd.startsWith(`${targetPath}${path.sep}`)) {
		throw new Error(`Refusing to remove the current working directory worktree: ${targetPath}`);
	}

	const removeArgs = ["worktree", "remove"];
	if (options.force) removeArgs.push("--force");
	removeArgs.push(targetPath);

	const removeResult = await runGit(pi, removeArgs, repoRoot, options.signal);
	if (removeResult.code !== 0) {
		throw new Error(
			`Failed to remove worktree ${targetPath}: ${removeResult.stderr || `exit ${removeResult.code}`}`,
		);
	}

	const branchToDelete = matched.branch ?? options.knownBranch;
	if (!options.deleteBranch) {
		return { worktreePath: targetPath };
	}

	if (!branchToDelete) {
		return { worktreePath: targetPath, branchNote: "No branch name associated with worktree." };
	}
	if (branchToDelete === "main" || branchToDelete === "master") {
		return { worktreePath: targetPath, branchNote: `Refused to delete protected branch "${branchToDelete}".` };
	}

	const deleteFlag = options.force ? "-D" : "-d";
	const deleteResult = await runGit(pi, ["branch", deleteFlag, branchToDelete], repoRoot, options.signal);
	if (deleteResult.code !== 0) {
		return {
			worktreePath: targetPath,
			branchNote: `Worktree removed, but branch "${branchToDelete}" was kept: ${deleteResult.stderr || `exit ${deleteResult.code}`}`,
		};
	}

	return {
		worktreePath: targetPath,
		deletedBranch: branchToDelete,
	};
}
