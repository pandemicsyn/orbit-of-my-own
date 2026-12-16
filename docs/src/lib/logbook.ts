import { frames } from './orbit';

export const chapters = { first: 'First flight', trade: 'Trading', yard: 'Shipyard' } as const;
type Chapter = keyof typeof chapters;
type Capture = { id: string; title: string; description: string; alt: string; chapter: Chapter };

const reuse = (id: (typeof frames)[number]['id'], chapter: Chapter): Capture => ({
  ...frames.find((frame) => frame.id === id)!,
  chapter,
});

export const logbook: Capture[] = [
  {
    chapter: 'first',
    id: 'license',
    title: 'Sign your license',
    description:
      'Leave the family fleet or start fresh after a tour in the Navy. Your background sets your ship and first job.',
    alt: 'Captain Mika Reyes choosing a portrait, background and homeworld at Ceres Registry.',
  },
  reuse('exchange', 'trade'),
  reuse('yard', 'yard'),
  reuse('chart', 'first'),
  reuse('deck', 'trade'),
  {
    chapter: 'yard',
    id: 'cutaway',
    title: 'Look inside a Leviathan',
    description:
      'Five cryogenic tanks take up most of the hull. The crew live and work in the small section up front.',
    alt: 'A side cutaway of the Leviathan showing the engine cluster, five tanks, crew quarters and bridge.',
  },
  {
    chapter: 'first',
    id: 'arrival',
    title: 'Make the deadline',
    description:
      'Mars fills the windscreen. You have six drums of water in the hold, a pump engineer on board and an early delivery bonus in reach.',
    alt: 'Mars approaching through the window of a Pipit on the way to Arcadia Exchange.',
  },
  {
    chapter: 'trade',
    id: 'orders',
    title: 'Put a route to work',
    description:
      'Set a fuel reserve, a minimum profit and a limit on flights. Let your captain run freight while you’re away.',
    alt: 'A four-flight standing order between Neptune and Titan with cash, fuel and time limits.',
  },
  reuse('liner', 'yard'),
  {
    chapter: 'first',
    id: 'mars',
    title: 'Get paid on Mars',
    description:
      'Read the receipt, count what’s left after fuel and pick the next load. Back to Ceres or on to Vesta?',
    alt: 'An arrival receipt for the Ceres run with 592 credits of profit and two possible onward jobs.',
  },
  {
    chapter: 'trade',
    id: 'accounts',
    title: 'Follow the money',
    description:
      'Compare recent trips and see how much of your fortune is tied up in ships. Decide what to save for next.',
    alt: 'The captain’s ledger with earnings by trip, cash flow and a register of ships.',
  },
  reuse('hangar', 'yard'),
];
