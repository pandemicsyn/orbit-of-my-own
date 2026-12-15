import GameCore

extension ShippingNetwork {
    var industries: [IndustrySite] {
        [
            .init("arcadia.works", "Arcadia Machine Works", at: mars,
                  input: ore, output: machinery, unitsIn: 3, unitsOut: 1, batches: 160, backup: earth, units: 2, reserve: 130, pay: 1090),
            .init("helios.forge", "Helios Forge", at: mercury,
                  input: ore, output: machinery, unitsIn: 3, unitsOut: 1, batches: 180, backup: earth, units: 3, reserve: 145, pay: 1440),
            .init("aerostat.farms", "High Cloud Farms", at: venus,
                  input: water, output: food, unitsIn: 1, unitsOut: 2, batches: 100, backup: earth, units: 4, reserve: 190, pay: 770),
            .init("gateway.mills", "Gateway Tool & Die", at: earth,
                  input: ore, output: machinery, unitsIn: 3, unitsOut: 1, batches: 160, backup: mercury, units: 2, reserve: 148, pay: 1170),
            .init("callisto.ice", "Callisto Ice Combine", at: callisto,
                  input: water, output: cells, unitsIn: 1, unitsOut: 2, batches: 80, backup: mars, units: 6, reserve: 167, pay: 1170)
        ]
    }
}
