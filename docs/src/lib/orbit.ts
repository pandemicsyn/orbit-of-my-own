export const title = 'An Orbit of My Own';
export const repo = 'https://github.com/pandemicsyn/orbit-of-my-own';
export const guide = repo + '/blob/main/ORBIT_MCP.md';
export const releases = repo + '/releases';
export const version = import.meta.env.ORBIT_VERSION || '0.1.0-beta.20';
if (!/^\d+\.\d+\.\d+(?:-beta\.\d+)?$/.test(version))
  throw Error('Expected a release number like 0.1.0-beta.20');
export const mac = releases + '/download/v' + version + '/An-Orbit-of-My-Own-' + version + '-macOS.dmg';
export const path = (relative: string) => import.meta.env.BASE_URL.replace(/\/$/, '') + '/' + relative;

export const frames = [
  {
    id: 'deck',
    title: 'Take the helm',
    description:
      'Watch Saturn slip past the flight deck on a run to Callisto. Port control and passing crews keep you company.',
    alt: 'Saturn outside the bridge window with a cargo manifest for Callisto Freeport.',
  },
  {
    id: 'exchange',
    title: 'Work the market',
    description:
      'A refinery on Titan has a load ready. Check the price, find a buyer and leave enough in the tank to get home.',
    alt: 'A Narwhal docked at Titan Stillwater with its warehouse prices and liquid methane order.',
  },
  {
    id: 'chart',
    title: 'Time your departure',
    description:
      'The planets keep moving. Compare an early delivery bonus with the extra fuel it takes to get there.',
    alt: 'Flight chart showing the planets, a route across the solar system and a choice of burns.',
  },
  {
    id: 'yard',
    title: 'Outgrow your first ship',
    description:
      'Keep a courier for express jobs or trade it in. A cryogenic hauler opens up the outer system’s gas trade.',
    alt: 'Leviathan gas carrier and the range of ships available in the Neptune shipyard.',
  },
  {
    id: 'liner',
    title: 'Travel between ships',
    description:
      'Leave a freighter parked at one station and ride a Starliner to pick up your next ship.',
    alt: 'Starliner and a departure board listing routes, times and fares.',
  },
  {
    id: 'hangar',
    title: 'Build your collection',
    description:
      'Keep a record of every hull you’ve owned. Set a savings target and earn the license for your next one.',
    alt: 'Career collection showing the captain’s ship history, a Cicada and other hulls to acquire.',
  },
] as const;
export const ships = [
  {
    id: 'pipit',
    maker: 'Kite Packet Works',
    model: 'Pipit',
    role: 'Fast packet',
    background: 'Under My Own Name',
    route: 'Ceres → Mars',
    hold: 16,
    fuel: 82,
    seats: 1,
    story:
      'Leave the family fleet with a ship of your own. Your first fare is Jo Ibarra, heading to Mars with six drums of water.',
  },
  {
    id: 'cicada',
    maker: 'Meridian Freight',
    model: 'Cicada',
    role: 'Light freighter',
    background: 'Dockworker',
    route: 'Ceres → Mars',
    hold: 24,
    fuel: 80,
    seats: 0,
    story:
      'Trade your job on the loading dock for a hold of your own. The coolant crews on Mars need ten drums of water.',
  },
  {
    id: 'petrel',
    maker: 'Pelagic Orbital',
    model: 'Petrel',
    role: 'Cabin courier',
    background: 'Off Watch',
    route: 'Earth-Luna → Venus',
    hold: 20,
    fuel: 108,
    seats: 1,
    story:
      'Leave the Terran Navy for the long way round. Lale Okafor has booked your private cabin for a run to Venus.',
  },
] as const;
