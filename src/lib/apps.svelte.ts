// The apps of the switcher and of "All apps": the modules' nav entries (the switcher's tiles), their
// "more" entries (Review, Pomodoro), then Stats and Settings. Not imported by any manifest (it reads
// the slots, which import the manifests).
import type { Component } from 'svelte';
import { page } from '$app/state';
import { slot } from './slots.svelte.ts';
import ChartColumn from '@lucide/svelte/icons/chart-column';
import Settings from '@lucide/svelte/icons/settings-2';
import FolderOpen from '@lucide/svelte/icons/folder-open';

export interface App {
	label: string;
	icon: Component;
	/** A page; without it, `run` is called (the pomodoro panel). */
	href?: string;
	run?: () => void;
	key?: string;
	badge?: () => number | undefined;
	/** One of the switcher's tiles. */
	tile?: boolean;
}

export function apps(): App[] {
	return [
		...slot('nav')
			.toSorted((a, b) => a.order - b.order)
			.map((n) => ({ ...n, tile: true })),
		...slot('more'),
		{ label: 'Stats', icon: ChartColumn, href: '/stats', key: 'g s' },
		{ label: 'Settings', icon: Settings, href: '/settings', key: 'g ,' }
	];
}

const PROJECT: App = { label: 'Project', icon: FolderOpen };

/** The app of the page that is open (a project page counts as its own). */
export function currentApp(list = apps()): App {
	const path = page.url.pathname;
	return list.find((a) => a.href && (path === a.href || path.startsWith(`${a.href}/`))) ?? PROJECT;
}

export const appTitle = (a: App) => (a.key ? `${a.label} (${a.key})` : a.label);
