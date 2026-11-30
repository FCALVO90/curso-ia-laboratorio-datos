const base = db.getSiblingDB("curso_ia");

const movies = base.getCollection("movielens_movies");
const ratings = base.getCollection("movielens_ratings");
const tags = base.getCollection("movielens_tags");
const genres = base.getCollection("movielens_genres");
const movieGenres = base.getCollection("movielens_movie_genres");

function titulo(texto) {
    print("\n============================================================");
    print(texto);
    print("============================================================");
}

titulo("TALLER MONGODB - MOVIELENS");

titulo("M01. Inventario general");
printjson({
    movies: movies.countDocuments({}),
    ratings: ratings.countDocuments({}),
    tags: tags.countDocuments({}),
    links: base.movielens_links.countDocuments({}),
    genres: genres.countDocuments({}),
    movie_genres: movieGenres.countDocuments({})
});

titulo("M02. Distribucion de ratings");
ratings.aggregate([
    {
        $group: {
            _id: "$rating",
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
            rating: "$_id",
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
    { $sort: { rating: 1 } }
]).forEach(printjson);

titulo("M03. Peliculas con mas valoraciones");
ratings.aggregate([
    {
        $group: {
            _id: "$movie_id",
            numero_ratings: { $sum: 1 },
            rating_medio: { $avg: "$rating" }
        }
    },
    { $sort: { numero_ratings: -1, rating_medio: -1 } },
    { $limit: 20 },
    {
        $lookup: {
            from: "movielens_movies",
            localField: "_id",
            foreignField: "movie_id",
            as: "movie"
        }
    },
    { $unwind: "$movie" },
    {
        $project: {
            _id: 0,
            movie_id: "$_id",
            title: "$movie.title",
            numero_ratings: 1,
            rating_medio: {
                $round: ["$rating_medio", 4]
            }
        }
    }
]).forEach(printjson);

titulo("M04. Mejores peliculas con minimo 50 votos");
ratings.aggregate([
    {
        $group: {
            _id: "$movie_id",
            numero_ratings: { $sum: 1 },
            rating_medio: { $avg: "$rating" }
        }
    },
    { $match: { numero_ratings: { $gte: 50 } } },
    { $sort: { rating_medio: -1, numero_ratings: -1 } },
    { $limit: 20 },
    {
        $lookup: {
            from: "movielens_movies",
            localField: "_id",
            foreignField: "movie_id",
            as: "movie"
        }
    },
    { $unwind: "$movie" },
    {
        $project: {
            _id: 0,
            movie_id: "$_id",
            title: "$movie.title",
            numero_ratings: 1,
            rating_medio: {
                $round: ["$rating_medio", 4]
            }
        }
    }
]).forEach(printjson);

titulo("M05. Usuarios mas activos");
ratings.aggregate([
    {
        $group: {
            _id: "$user_id",
            ratings: { $sum: 1 },
            rating_medio: { $avg: "$rating" },
            timestamp_min: { $min: "$rating_timestamp" },
            timestamp_max: { $max: "$rating_timestamp" }
        }
    },
    { $sort: { ratings: -1 } },
    { $limit: 20 },
    {
        $project: {
            _id: 0,
            user_id: "$_id",
            ratings: 1,
            rating_medio: {
                $round: ["$rating_medio", 4]
            },
            primera_actividad: {
                $toDate: {
                    $multiply: ["$timestamp_min", 1000]
                }
            },
            ultima_actividad: {
                $toDate: {
                    $multiply: ["$timestamp_max", 1000]
                }
            }
        }
    }
]).forEach(printjson);

titulo("M06. Generos mas frecuentes");
movieGenres.aggregate([
    {
        $group: {
            _id: "$genre_id",
            peliculas: { $sum: 1 }
        }
    },
    {
        $lookup: {
            from: "movielens_genres",
            localField: "_id",
            foreignField: "genre_id",
            as: "genre"
        }
    },
    { $unwind: "$genre" },
    {
        $project: {
            _id: 0,
            genre: "$genre.genre",
            peliculas: 1
        }
    },
    { $sort: { peliculas: -1, genre: 1 } }
]).forEach(printjson);

titulo("M07. Tags mas frecuentes");
tags.aggregate([
    {
        $project: {
            tag_normalizado: {
                $toLower: {
                    $trim: { input: "$tag" }
                }
            }
        }
    },
    {
        $group: {
            _id: "$tag_normalizado",
            usos: { $sum: 1 }
        }
    },
    { $sort: { usos: -1, _id: 1 } },
    { $limit: 30 },
    {
        $project: {
            _id: 0,
            tag_normalizado: "$_id",
            usos: 1
        }
    }
]).forEach(printjson);

titulo("M08. Peliculas mas etiquetadas");
tags.aggregate([
    {
        $group: {
            _id: "$movie_id",
            numero_tags: { $sum: 1 },
            tags_distintos: {
                $addToSet: {
                    $toLower: {
                        $trim: { input: "$tag" }
                    }
                }
            }
        }
    },
    {
        $set: {
            numero_tags_distintos: {
                $size: "$tags_distintos"
            }
        }
    },
    { $sort: { numero_tags: -1, numero_tags_distintos: -1 } },
    { $limit: 20 },
    {
        $lookup: {
            from: "movielens_movies",
            localField: "_id",
            foreignField: "movie_id",
            as: "movie"
        }
    },
    { $unwind: "$movie" },
    {
        $project: {
            _id: 0,
            movie_id: "$_id",
            title: "$movie.title",
            numero_tags: 1,
            tags_distintos: "$numero_tags_distintos"
        }
    }
]).forEach(printjson);

titulo("M09. Actividad mensual");
ratings.aggregate([
    {
        $set: {
            fecha: {
                $toDate: {
                    $multiply: ["$rating_timestamp", 1000]
                }
            }
        }
    },
    {
        $group: {
            _id: {
                $dateTrunc: {
                    date: "$fecha",
                    unit: "month"
                }
            },
            ratings: { $sum: 1 },
            usuarios: { $addToSet: "$user_id" },
            rating_medio: { $avg: "$rating" }
        }
    },
    {
        $project: {
            _id: 0,
            mes: "$_id",
            ratings: 1,
            usuarios_activos: {
                $size: "$usuarios"
            },
            rating_medio: {
                $round: ["$rating_medio", 4]
            }
        }
    },
    { $sort: { mes: 1 } }
]).forEach(printjson);

titulo("M10. Peliculas sin ratings");
movies.aggregate([
    {
        $lookup: {
            from: "movielens_ratings",
            localField: "movie_id",
            foreignField: "movie_id",
            as: "ratings"
        }
    },
    {
        $match: {
            ratings: { $size: 0 }
        }
    },
    {
        $project: {
            _id: 0,
            movie_id: 1,
            title: 1
        }
    },
    { $sort: { movie_id: 1 } }
]).forEach(printjson);

print("\nFIN TALLER MOVIELENS MONGODB");
