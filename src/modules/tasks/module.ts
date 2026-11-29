import { goto } from '$app/navigation';
import type { ClientModule } from '#lib/modules.ts';
import { create, db } from '#lib/data.svelte.ts';
import { inFocus, ui } from '#lib/ui.svelte.ts';
import { isInbox, localIso } from '#lib/tasks.ts';
import { describeWhen, parseWhen } from '#lib/when.ts';
import TaskEditor from './TaskEditor.svelte';
import { calendarsTab } from '#lib/components/settings/calendarsTab.ts';
import ListTodo from '@lucide/svelte/icons/list-todo';
import CalendarPane from './CalendarPane.svelte';
import ProjectTasks from './ProjectTasks.svelte';

export default {
	id: 'tasks',
	nav: [
		{
			href: '/tasks',
			label: 'Tasks',
			icon: ListTodo,
			key: 'g t',
			order: 20,
			badge: () => db.tasks.all.filter((t) => isInbox(t) && inFocus(t)).length
		}
	],
	commands: [{ label: 'Go to Tasks', run: () => goto('/tasks') }],
	create: [
		{
			label: 'New task',
			// a written time schedules it, a day alone is its deadline ("Pay rent fri")
			run: async (text) => {
				const w = parseWhen(text);
				const when = !w
					? {}
					: w.allDay
						? { deadline: localIso(w.start, true) }
						: { start: w.start.toISOString(), end: w.end?.toISOString() };
				const t = await create('tasks', {
					title: (w?.title || text).trim(),
					projectId: ui.project,
					...when
				});
				ui.task = t.id;
			},
			schedule: (text) => {
				const w = parseWhen(text);
				return w && { title: w.title || text, when: (w.allDay ? 'Due ' : '') + describeWhen(w) };
			}
		}
	],
	search: { tasks: 'Tasks' },
	keys: { 'g t': () => goto('/tasks') },
	shortcuts: [['g t', 'Tasks']],
	panels: [TaskEditor],
	// the tasks' CalDAV account is set up there too
	settingsTabs: [calendarsTab],
	projectSections: [{ order: 10, column: 1, component: ProjectTasks }],
	calendarAside: [CalendarPane]
} satisfies ClientModule;
