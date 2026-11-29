export function createMutex() {
	let tail = Promise.resolve();
	return async (operation) => {
		const previous = tail;
		let release;
		tail = new Promise((resolve) => { release = resolve; });
		await previous;
		try {
			return await operation();
		} finally {
			release();
		}
	};
}

const CODEX = "chatgpt-codex-connector[bot]";

export function parseCodexReview(comments, inline, reactions, commitSha, reactionSince) {
	const findings = inline.filter((entry) => entry.user?.login === CODEX &&
		(entry.original_commit_id ?? entry.commit_id) === commitSha && !entry.in_reply_to_id)
		.map((entry) => {
			const title = entry.body.trim().split("\n", 1)[0];
			const severity = title.match(/\bP[0-4](?=\b|[-_])/i)?.[0].toUpperCase() ?? "unrated";
			const excerpt = title.replace(/!\[[^\]]*\]\([^)]*\)|<\/?sub>|\*\*/g, "").trim();
			return {
				path: entry.path,
				line: entry.line ?? entry.original_line ?? null,
				severity,
				excerpt: excerpt.slice(0, 180),
			};
		});

	const states = new Map();
	let foreignState = false;
	for (const entry of comments) {
		if (entry.user?.login !== CODEX) continue;
		const marker = entry.body.match(/<!--\s*codex-review-state:v1\s+(.*?)\s*-->/s);
		if (!marker) continue;
		try {
			const payload = JSON.parse(marker[1]);
			for (const key of ["code_review", "security_review"]) {
				const review = payload?.[key];
				if (review?.commit_sha === commitSha) states.set(key, review);
				else if (review?.commit_sha) foreignState = true;
			}
		} catch {
			continue;
		}
	}

	const reviews = [...states.values()];
	const failed = reviews.some((review) => ["failed", "error", "cancelled", "canceled"].includes(review.status));
	if (failed) return { status: "failed", findings };
	const code = states.get("code_review");
	const security = states.get("security_review");
	if (code?.status === "completed" && (!security || ["completed", "skipped"].includes(security.status))) {
		const unresolved = reviews.some((review) => review.has_unresolved_findings ||
			(review.has_any_findings && review.has_unresolved_findings !== false));
		return { status: findings.length || unresolved ? "findings" : "passed", findings };
	}
	if (!states.size && findings.length) return { status: "findings", findings };
	const approved = !states.size && !foreignState && reactions.some((entry) => entry.user?.login === CODEX &&
		entry.content === "+1" && Date.parse(entry.created_at) > reactionSince);
	return { status: approved ? "passed" : "pending", findings };
}

export function createReviewRounds() {
	const tracked = new Map();
	return (repo, prNumber, sha, maxRounds) => {
		const key = `${repo.toLowerCase()}#${prNumber}`;
		const commits = tracked.get(key) ?? new Map();
		const prior = commits.get(sha);
		if (prior !== undefined) return { round: prior, allowed: prior <= maxRounds };
		const round = commits.size + 1;
		if (round > maxRounds) return { round, allowed: false };
		commits.set(sha, round);
		tracked.set(key, commits);
		return { round, allowed: true };
	};
}

export function createPrWatchState() {
	const passedCodex = new Set();
	const acceptedHeads = new Map();
	return {
		markCodexPassed(repo, prNumber, sha) {
			passedCodex.add(prShaKey(repo, prNumber, sha));
		},
		hasCodexPassed(repo, prNumber, sha) {
			return passedCodex.has(prShaKey(repo, prNumber, sha));
		},
		markAcceptedHead(repo, prNumber, sha) {
			acceptedHeads.set(prKey(repo, prNumber), sha);
		},
		getAcceptedHead(repo, prNumber) {
			return acceptedHeads.get(prKey(repo, prNumber));
		},
	};
}

export function prKey(repo, prNumber) {
	return `${repo.toLowerCase()}#${prNumber}`;
}

export function prShaKey(repo, prNumber, sha) {
	return `${prKey(repo, prNumber)}@${sha.toLowerCase()}`;
}

export function resolveExpectedHeadSha(liveHeadSha, expectedHeadSha) {
	if (!expectedHeadSha) return liveHeadSha;
	const normalizedExpected = expectedHeadSha.trim().toLowerCase();
	const normalizedLive = liveHeadSha.trim().toLowerCase();
	if (!/^[0-9a-f]{7,40}$/.test(normalizedExpected)) {
		throw new Error(`Invalid expectedHeadSha "${expectedHeadSha}".`);
	}
	if (!normalizedLive.startsWith(normalizedExpected)) {
		throw new Error(`PR head ${liveHeadSha} does not match expected ${expectedHeadSha}; refusing to merge.`);
	}
	return normalizedExpected.length === 40 ? normalizedExpected : liveHeadSha;
}

export function resolveReactionSince({
	requestCodexReview,
	requested,
	commitTimestampMs,
	requestTimestampMs,
	startedAtMs,
}) {
	if (requestCodexReview && requested) {
		return Number.isFinite(requestTimestampMs) ? requestTimestampMs : startedAtMs;
	}
	if (Number.isFinite(commitTimestampMs)) return commitTimestampMs;
	return startedAtMs;
}

const DELIVERY_HEADER = ["Implementer model", "Implementer tokens", "Rework rounds", "Dispatch to merge",
	"Defects found in review", "Defects found in acceptance"];

function cells(line) {
	return line.trim().replace(/^\||\|$/g, "").split(/(?<!\\)\|/).map((cell) => cell.trim());
}

export function fillDeliveryRecord(body, values) {
	const lines = body.split(/(?<=\n)/);
	const section = lines.findIndex((line) => /^##\s+Delivery record[ \t]*$/i.test(line.trimEnd()));
	if (section < 0) return body;
	for (let i = section + 1; i + 2 < lines.length; i++) {
		if (/^#{1,2}\s/.test(lines[i])) break;
		if (cells(lines[i]).join("\t") !== DELIVERY_HEADER.join("\t")) continue;
		const rule = cells(lines[i + 1]);
		const row = lines[i + 2];
		if (rule.length !== DELIVERY_HEADER.length || !rule.every((cell) => /^:?-{3,}:?$/.test(cell))) continue;
		if (!row.trimStart().startsWith("|") || cells(row).length !== DELIVERY_HEADER.length) continue;
		const updated = cells(row).map((cell, index) => {
			if (cell || values[index] == null) return cell;
			return String(values[index]).replace(/\|/g, "\\|").replace(/\s+/g, " ").trim();
		});
		const newline = row.match(/\r?\n$/)?.[0] ?? "";
		lines[i + 2] = `| ${updated.join(" | ")} |${newline}`;
		return lines.join("");
	}
	return body;
}
