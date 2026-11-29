import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export function commandRunner(pi: ExtensionAPI, cwd: string, signal?: AbortSignal) {
	const run = (command: string, args: string[], options?: { cwd?: string; timeout?: number; maxBuffer?: number }) => {
		signal?.throwIfAborted();
		return pi.exec(command, args, { cwd, signal, timeout: 30_000, ...options });
	};
	const checked = async (command: string, args: string[], options?: Parameters<typeof run>[2]) => {
		const result = await run(command, args, options);
		if (result.code !== 0 || result.killed || result.truncated) {
			const reason = result.stderr.trim() || result.stdout.trim() || `exit ${result.code}`;
			throw new Error(`${command} ${args[0]}: ${reason.slice(-1500)}`);
		}
		return result.stdout;
	};
	return { run, checked };
}

export type Commands = ReturnType<typeof commandRunner>;

export interface PullRequest {
	number: number;
	headRefOid: string;
	headRefName: string;
	isCrossRepository: boolean;
	state: string;
	body: string;
}

export async function readPullRequest(commands: Commands, repo: string, number: number): Promise<PullRequest> {
	const fields = "number,headRefOid,headRefName,isCrossRepository,state,body";
	return JSON.parse(await commands.checked("gh", ["pr", "view", String(number), "--repo", repo, "--json", fields]));
}

export async function resolveRepository(commands: Commands, repo?: string) {
	if (repo && !/^(?:[\w.-]+\/)?[\w.-]+\/[\w.-]+$/.test(repo)) {
		throw new Error("Use OWNER/REPO or HOST/OWNER/REPO for repo.");
	}
	const args = ["repo", "view"];
	if (repo) args.push(repo);
	const data: { nameWithOwner: string; url: string } = JSON.parse(
		await commands.checked("gh", [...args, "--json", "nameWithOwner,url"]),
	);
	const host = new URL(data.url).hostname;
	return { host, name: data.nameWithOwner, selector: `${host}/${data.nameWithOwner}` };
}
