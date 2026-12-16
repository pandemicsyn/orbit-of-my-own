// These are examples for the player to copy to their client, never live game calls.
export const scenarios = [
  {
    name: 'Surprise',
    access: 'Game Master',
    prompt:
      'Book one surprise somewhere in the solar system in the next 100 game years. Don’t tell me what it is or when it hits.',
    outcome:
      'Your agent books the event. Orbit keeps the story and date secret. Your response can open a new freight route for the rest of this career.',
  },
  {
    name: 'Mission',
    access: 'World Builder',
    prompt:
      'Write me a three-job campaign on Mars. If I miss the last delivery, have a rival buy the factory. Test it and send it for review.',
    outcome:
      'Your agent can write branching contracts with in-game deadlines. Once you install the pack, the outcome can change who owns a factory and how much it produces.',
  },
  {
    name: 'Shortage',
    access: 'Game Master · Guest invitation',
    prompt:
      'Give Ceres a shortage of energy cells and Callisto a surplus. Test the fallout, then use one of my invited energy stories.',
    outcome:
      'A news story changes supply and demand. A route you ran for weeks could hit its spending limit, while a new one turns a profit. You choose the budget and pacing.',
  },
  {
    name: 'Ship',
    access: 'World Builder',
    prompt:
      'Design a longer-range successor to the Caravel. Rehearse the launch, compare resale prices and submit it for review.',
    outcome:
      'A new model can push the original into the used market. Keep your old ship flying, trade up, or try to collect both.',
  },
  {
    name: 'Industry',
    access: 'World Builder',
    prompt:
      'Propose a new trade good with two rival labs competing to make it. Show me how each would change the food supply.',
    outcome:
      'Your agent can test two futures against a copy of the same economy. Approve a proposal in the game, then help one lab win by delivering its supplies.',
  },
];
