// A condensed selection of decisions from The Family Business.
// No model, network request or game connection is involved in this page.
import { path } from './orbit';
export const story = [
  {
    image: 'convoy',
    sender: 'Lea · Your sister',
    text: '“Our pump finally quit. We’re stuck at Ceres, and the factory on Mars just cut the night shift. Can you bring the parts? Otherwise I’ll call Keel.”',
    choices: [
      ['Fly the parts to Ceres', 1],
      ['Tell her to call Keel', 2],
    ],
  },
  {
    image: 'tools',
    sender: 'Ivo · Night foreman',
    text: '“Your sister’s flying again. Bring her ore sample to Mars and the crew can bid for the factory. Keel wants you to carry their buyout offer instead.”',
    choices: [
      ['Carry the ore sample', 3],
      ['Deliver Keel’s offer', 4],
    ],
  },
  {
    image: 'mars',
    sender: 'The deal · Bridge loan',
    text: 'Keel pays for the repair and takes control of the works. Three shifts survive. In this career, your family flies for a new owner.',
    choices: [],
  },
  {
    image: 'orbit',
    sender: 'Lea · Your sister',
    text: '“The ore passed inspection. We need one last delivery to Earth-Luna. Get two cutting heads to the hearing and the crew can buy the works.”',
    choices: [
      ['Make the final delivery', 5],
      ['Decline the contract', 4],
    ],
  },
  {
    image: 'works',
    sender: 'The deal · Keel Consolidated',
    text: 'Keel takes the deed. Three shifts are back. The ore still moves, but the next captain who lands here will see a different name over the door.',
    choices: [],
  },
  {
    image: 'crew',
    sender: 'The deal · Workers’ cooperative',
    text: 'The crew owns the factory. Every shift is back on the clock. They’ve engraved the name of your ship on the brass plate by the door.',
    choices: [],
  },
].map((scene) => ({ ...scene, src: path('wire/' + scene.image + '.webp') }));
