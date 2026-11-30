const base = db.getSiblingDB("curso_ia");
const wine = base.getCollection("wine");

function titulo(texto) {
    print("\n============================================================");
    print(texto);
    print("============================================================");
}

titulo("TALLER MONGODB - WINE QUALITY");

titulo("W01. Inventario general");
printjson({
    registros: wine.countDocuments({}),
    tintos: wine.countDocuments({ tipo_vino: "red" }),
    blancos: wine.countDocuments({ tipo_vino: "white" })
});

titulo("W02. Resumen por tipo de vino");
wine.aggregate([
    {
        $group: {
            _id: "$tipo_vino",
            registros: { $sum: 1 },
            quality_media: { $avg: "$quality" },
            alcohol_medio: { $avg: "$alcohol" },
            density_media: { $avg: "$density" }
        }
    },
    { $sort: { _id: 1 } }
]).forEach(printjson);

titulo("W03. Distribucion de quality por tipo");
wine.aggregate([
    {
        $group: {
            _id: {
                tipo_vino: "$tipo_vino",
                quality: "$quality"
            },
            registros: { $sum: 1 }
        }
    },
    {
        $setWindowFields: {
            partitionBy: "$_id.tipo_vino",
            output: {
                total_tipo: {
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
            tipo_vino: "$_id.tipo_vino",
            quality: "$_id.quality",
            registros: 1,
            porcentaje_tipo: {
                $round: [
                    {
                        $multiply: [
                            {
                                $divide: [
                                    "$registros",
                                    "$total_tipo"
                                ]
                            },
                            100
                        ]
                    },
                    2
                ]
            }
        }
    },
    { $sort: { tipo_vino: 1, quality: 1 } }
]).forEach(printjson);

titulo("W04. Vinos con quality >= 7");
wine.aggregate([
    { $match: { quality: { $gte: 7 } } },
    {
        $group: {
            _id: "$tipo_vino",
            registros: { $sum: 1 },
            alcohol_medio: { $avg: "$alcohol" },
            sulphates_medio: { $avg: "$sulphates" }
        }
    },
    { $sort: { _id: 1 } }
]).forEach(printjson);

titulo("W05. Calidad baja, media y alta");
wine.aggregate([
    {
        $set: {
            nivel_calidad: {
                $switch: {
                    branches: [
                        {
                            case: { $lte: ["$quality", 4] },
                            then: "baja"
                        },
                        {
                            case: { $lte: ["$quality", 6] },
                            then: "media"
                        }
                    ],
                    default: "alta"
                }
            }
        }
    },
    {
        $group: {
            _id: {
                tipo_vino: "$tipo_vino",
                nivel_calidad: "$nivel_calidad"
            },
            registros: { $sum: 1 },
            alcohol_medio: { $avg: "$alcohol" },
            volatile_acidity_media: {
                $avg: "$volatile_acidity"
            }
        }
    },
    {
        $sort: {
            "_id.tipo_vino": 1,
            "_id.nivel_calidad": 1
        }
    }
]).forEach(printjson);

titulo("W06. Top 10 por quality y alcohol");
wine.find(
    {},
    {
        _id: 0,
        wine_id: 1,
        tipo_vino: 1,
        quality: 1,
        alcohol: 1,
        volatile_acidity: 1,
        density: 1,
        sulphates: 1
    }
)
.sort({ quality: -1, alcohol: -1, wine_id: 1 })
.limit(10)
.forEach(printjson);

titulo("W07. Duplicados fisicoquimicos conservados");
wine.aggregate([
    {
        $group: {
            _id: {
                tipo_vino: "$tipo_vino",
                fixed_acidity: "$fixed_acidity",
                volatile_acidity: "$volatile_acidity",
                citric_acid: "$citric_acid",
                residual_sugar: "$residual_sugar",
                chlorides: "$chlorides",
                free_sulfur_dioxide: "$free_sulfur_dioxide",
                total_sulfur_dioxide: "$total_sulfur_dioxide",
                density: "$density",
                ph: "$ph",
                sulphates: "$sulphates",
                alcohol: "$alcohol",
                quality: "$quality"
            },
            repeticiones: { $sum: 1 }
        }
    },
    { $match: { repeticiones: { $gt: 1 } } },
    {
        $group: {
            _id: null,
            duplicados_conservados: {
                $sum: {
                    $subtract: ["$repeticiones", 1]
                }
            }
        }
    },
    { $project: { _id: 0 } }
]).forEach(printjson);

print("\nFIN TALLER WINE MONGODB");
