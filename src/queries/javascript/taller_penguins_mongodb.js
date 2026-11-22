const base = db.getSiblingDB("curso_ia");
const penguins = base.getCollection("penguins");

function titulo(texto) {
    print("\n============================================================");
    print(texto);
    print("============================================================");
}

titulo("TALLER MONGODB - PALMER PENGUINS");

titulo("P01. Inventario y calidad");
printjson({
    registros: penguins.countDocuments({}),
    completos: penguins.countDocuments({
        registro_completo: true
    }),
    incompletos: penguins.countDocuments({
        registro_completo: false
    }),
    sin_biometria: penguins.countDocuments({
        n_biometricas_disponibles: 0
    }),
    sex_nulos: penguins.countDocuments({
        sex: null
    })
});

titulo("P02. Distribucion por especie");
penguins.aggregate([
    {
        $group: {
            _id: "$species",
            registros: { $sum: 1 }
        }
    },
    {
        $setWindowFields: {
            output: {
                total: {
                    $sum: "$registros",
                    window: {
                        documents: ["unbounded", "unbounded"]
                    }
                }
            }
        }
    },
    {
        $project: {
            _id: 0,
            species: "$_id",
            registros: 1,
            porcentaje: {
                $round: [
                    {
                        $multiply: [
                            { $divide: ["$registros", "$total"] },
                            100
                        ]
                    },
                    2
                ]
            }
        }
    },
    { $sort: { registros: -1 } }
]).forEach(printjson);

titulo("P03. Resumen biometrico por especie");
penguins.aggregate([
    {
        $group: {
            _id: "$species",
            registros: { $sum: 1 },
            masa_media_g: { $avg: "$body_mass_g" },
            aleta_media_mm: { $avg: "$flipper_length_mm" },
            pico_largo_medio_mm: { $avg: "$bill_length_mm" },
            pico_profundo_medio_mm: { $avg: "$bill_depth_mm" }
        }
    },
    { $sort: { _id: 1 } }
]).forEach(printjson);

titulo("P04. Distribucion por especie y sexo");
penguins.aggregate([
    {
        $group: {
            _id: {
                species: "$species",
                sex: {
                    $ifNull: ["$sex", "no_informado"]
                }
            },
            registros: { $sum: 1 },
            masa_media_g: { $avg: "$body_mass_g" }
        }
    },
    {
        $sort: {
            "_id.species": 1,
            "_id.sex": 1
        }
    }
]).forEach(printjson);

titulo("P05. Registros incompletos");
penguins.find(
    { registro_completo: false },
    {
        _id: 0,
        penguin_id: 1,
        species: 1,
        island: 1,
        year: 1,
        sex: 1,
        n_biometricas_disponibles: 1,
        registro_completo: 1
    }
)
.sort({ penguin_id: 1 })
.forEach(printjson);

titulo("P06. Nulos por variable");
printjson({
    bill_length_nulos: penguins.countDocuments({
        bill_length_mm: null
    }),
    bill_depth_nulos: penguins.countDocuments({
        bill_depth_mm: null
    }),
    flipper_nulos: penguins.countDocuments({
        flipper_length_mm: null
    }),
    body_mass_nulos: penguins.countDocuments({
        body_mass_g: null
    }),
    sex_nulos: penguins.countDocuments({
        sex: null
    })
});

titulo("P07. Ejemplares mas pesados por especie");
penguins.aggregate([
    { $match: { body_mass_g: { $ne: null } } },
    { $sort: { species: 1, body_mass_g: -1 } },
    {
        $group: {
            _id: "$species",
            ejemplares: {
                $push: {
                    penguin_id: "$penguin_id",
                    island: "$island",
                    sex: "$sex",
                    body_mass_g: "$body_mass_g",
                    flipper_length_mm: "$flipper_length_mm"
                }
            }
        }
    },
    {
        $project: {
            _id: 0,
            species: "$_id",
            top_5: {
                $slice: ["$ejemplares", 5]
            }
        }
    },
    { $sort: { species: 1 } }
]).forEach(printjson);

titulo("P08. Evolucion por año y especie");
penguins.aggregate([
    {
        $group: {
            _id: {
                year: "$year",
                species: "$species"
            },
            registros: { $sum: 1 },
            masa_media_g: { $avg: "$body_mass_g" }
        }
    },
    {
        $sort: {
            "_id.year": 1,
            "_id.species": 1
        }
    }
]).forEach(printjson);

print("\nFIN TALLER PENGUINS MONGODB");
