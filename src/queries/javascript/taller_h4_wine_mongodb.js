/*
H4 - Taller de consultas Wine - MongoDB

Replica Q01-Q15 del taller PostgreSQL.
Genera CSV comparables consulta por consulta.

BLOQUE 1:
- Configuracion
- Funciones auxiliares
- Q01 Inventario general
- Q02 Resumen de particiones
- Q03 Distribucion de quality
- Q04 Tipo de vino y quality
- Q05 Perfil estadistico
*/

const fs = require("fs");
const path = require("path");

const dbWine = db.getSiblingDB("wine");

const salidaBase =
  "salidas/wine/queries/mongodb";

const salidaCSV = path.join(
  salidaBase,
  "csv"
);

const salidaJSON = path.join(
  salidaBase,
  "json"
);

const salidaTXT = path.join(
  salidaBase,
  "txt"
);

fs.mkdirSync(
  salidaCSV,
  { recursive: true }
);

fs.mkdirSync(
  salidaJSON,
  { recursive: true }
);

fs.mkdirSync(
  salidaTXT,
  { recursive: true }
);


// ============================================================
// COLECCIONES
// ============================================================

const particiones =
  dbWine.h4_particiones;

const metricas =
  dbWine.h4_metricas_particiones;

const perfil =
  dbWine.h4_perfil_variables;

const parametros =
  dbWine.h4_parametros_pipeline;

const validaciones =
  dbWine.h4_validaciones;

const dashboard =
  dbWine.h4_dashboard_quality;


const ordenParticion = {
  train: 1,
  validation: 2,
  test: 3
};


// ============================================================
// FUNCIONES AUXILIARES
// ============================================================

function titulo(texto) {

  print("");

  print(
    "=".repeat(72)
  );

  print(texto);

  print(
    "=".repeat(72)
  );
}


function csvValor(valor) {

  if (
    valor === null ||
    valor === undefined
  ) {
    return "";
  }

  if (
    typeof valor === "boolean"
  ) {
    return valor
      ? "true"
      : "false";
  }

  const texto = String(valor);

  if (
    texto.includes(",") ||
    texto.includes('"') ||
    texto.includes("\n")
  ) {

    return (
      '"' +
      texto.replaceAll(
        '"',
        '""'
      ) +
      '"'
    );
  }

  return texto;
}


function guardarCSV(
  nombre,
  filas,
  columnas
) {

  const lineas = [
    columnas.join(",")
  ];

  for (
    const fila
    of filas
  ) {

    lineas.push(
      columnas
        .map(
          columna =>
            csvValor(
              fila[columna]
            )
        )
        .join(",")
    );
  }

  const ruta = path.join(
    salidaCSV,
    nombre
  );

  fs.writeFileSync(
    ruta,
    lineas.join("\n") + "\n",
    "utf8"
  );

  print(
    `CSV: ${nombre} (${filas.length} filas)`
  );
}


function guardarJSON(
  nombre,
  datos
) {

  fs.writeFileSync(
    path.join(
      salidaJSON,
      nombre
    ),
    JSON.stringify(
      datos,
      null,
      2
    ) + "\n",
    "utf8"
  );
}


function ordenarParticiones(
  filas
) {

  return filas.sort(
    (a, b) =>
      ordenParticion[
        a.particion
      ]
      -
      ordenParticion[
        b.particion
      ]
  );
}


function media(valores) {

  if (
    valores.length === 0
  ) {
    return null;
  }

  return valores.reduce(
    (
      total,
      valor
    ) =>
      total + valor,
    0
  ) / valores.length;
}


function mediana(valores) {

  if (
    valores.length === 0
  ) {
    return null;
  }

  const copia = [
    ...valores
  ].sort(
    (a, b) =>
      a - b
  );

  const centro = Math.floor(
    copia.length / 2
  );

  if (
    copia.length % 2 === 0
  ) {

    return (
      copia[
        centro - 1
      ]
      +
      copia[
        centro
      ]
    ) / 2;
  }

  return copia[
    centro
  ];
}


function desviacionMuestral(
  valores
) {

  if (
    valores.length < 2
  ) {
    return null;
  }

  const promedio =
    media(valores);

  const suma = valores.reduce(
    (
      total,
      valor
    ) =>
      total +
      Math.pow(
        valor - promedio,
        2
      ),
    0
  );

  return Math.sqrt(
    suma /
    (
      valores.length - 1
    )
  );
}


function correlacion(
  valoresX,
  valoresY
) {

  if (
    valoresX.length !==
      valoresY.length
    ||
    valoresX.length < 2
  ) {
    return null;
  }

  const mediaX =
    media(valoresX);

  const mediaY =
    media(valoresY);

  let sumaXY = 0;
  let sumaX2 = 0;
  let sumaY2 = 0;

  for (
    let i = 0;
    i < valoresX.length;
    i += 1
  ) {

    const dx =
      valoresX[i]
      - mediaX;

    const dy =
      valoresY[i]
      - mediaY;

    sumaXY +=
      dx * dy;

    sumaX2 +=
      dx * dx;

    sumaY2 +=
      dy * dy;
  }

  return (
    sumaXY /
    Math.sqrt(
      sumaX2
      * sumaY2
    )
  );
}


function documentosParticion(
  nombre
) {

  return particiones.find(
    {
      particion:
        nombre
    },
    {
      _id: 0
    }
  ).toArray();
}


// ============================================================
// VALIDACION INICIAL
// ============================================================

titulo(
  "H4 - TALLER MONGODB WINE"
);

const totalInicial =
  particiones.countDocuments(
    {}
  );

print(
  "Documentos h4_particiones:",
  totalInicial
);

if (
  totalInicial !== 6497
) {

  throw new Error(
    "h4_particiones debe contener exactamente 6497 documentos."
  );
}


const incompletos =
  particiones.countDocuments(
    {
      $or: [
        {
          fixed_acidity: {
            $exists: false
          }
        },
        {
          volatile_acidity: {
            $exists: false
          }
        },
        {
          citric_acid: {
            $exists: false
          }
        },
        {
          residual_sugar: {
            $exists: false
          }
        },
        {
          chlorides: {
            $exists: false
          }
        },
        {
          free_sulfur_dioxide: {
            $exists: false
          }
        },
        {
          total_sulfur_dioxide: {
            $exists: false
          }
        },
        {
          density: {
            $exists: false
          }
        },
        {
          ph: {
            $exists: false
          }
        },
        {
          sulphates: {
            $exists: false
          }
        },
        {
          alcohol: {
            $exists: false
          }
        }
      ]
    }
  );

print(
  "Documentos incompletos:",
  incompletos
);

if (
  incompletos !== 0
) {

  throw new Error(
    "Existen documentos sin variables fisicoquimicas."
  );
}


const resultados = {};


// ============================================================
// Q01. INVENTARIO GENERAL
// ============================================================

titulo(
  "Q01. INVENTARIO GENERAL"
);

const totalDocumentos =
  particiones.countDocuments(
    {}
  );

const wineIdsUnicos =
  particiones.distinct(
    "wine_id"
  ).length;

const gruposUnicos =
  particiones.distinct(
    "grupo_duplicado"
  ).length;

const particionesUnicas =
  particiones.distinct(
    "particion"
  ).length;


const q01 = [
  {
    filas_totales:
      totalDocumentos,

    wine_id_unicos:
      wineIdsUnicos,

    grupos_unicos:
      gruposUnicos,

    duplicados_adicionales:
      totalDocumentos
      - gruposUnicos,

    particiones:
      particionesUnicas
  }
];


printjson(
  q01
);


guardarCSV(
  "01_inventario_h4.csv",
  q01,
  [
    "filas_totales",
    "wine_id_unicos",
    "grupos_unicos",
    "duplicados_adicionales",
    "particiones"
  ]
);


resultados.Q01 =
  q01;


// ============================================================
// Q02. RESUMEN DE PARTICIONES
// ============================================================

titulo(
  "Q02. RESUMEN DE PARTICIONES"
);


const q02 =
  metricas.find(
    {},
    {
      _id: 0,
      fecha_actualizacion: 0
    }
  ).toArray();


ordenarParticiones(
  q02
);


for (
  const fila
  of q02
) {

  const datos =
    documentosParticion(
      fila.particion
    );

  const quality =
    datos.map(
      documento =>
        documento.quality
    );

  fila.quality_mediana =
    mediana(
      quality
    );

  fila.quality_std =
    desviacionMuestral(
      quality
    );
}


printjson(
  q02
);


guardarCSV(
  "02_resumen_particiones_h4.csv",
  q02,
  [
    "particion",
    "filas",
    "porcentaje",
    "wine_id_unicos",
    "grupos_unicos",
    "quality_media",
    "quality_mediana",
    "quality_std",
    "quality_min",
    "quality_max",
    "vino_red",
    "vino_white"
  ]
);


resultados.Q02 =
  q02;


// ============================================================
// Q03. DISTRIBUCION DE QUALITY
// ============================================================

titulo(
  "Q03. DISTRIBUCION DE QUALITY"
);


const q03 =
  particiones.aggregate(
    [
      {
        $group: {
          _id: {
            particion:
              "$particion",

            quality:
              "$quality"
          },

          filas: {
            $sum: 1
          }
        }
      },

      {
        $project: {
          _id: 0,

          particion:
            "$_id.particion",

          quality:
            "$_id.quality",

          filas: 1
        }
      }
    ]
  ).toArray();


q03.sort(
  (a, b) =>
    ordenParticion[
      a.particion
    ]
    -
    ordenParticion[
      b.particion
    ]
    ||
    a.quality
    - b.quality
);


printjson(
  q03
);


guardarCSV(
  "03_distribucion_quality_h4.csv",
  q03,
  [
    "particion",
    "quality",
    "filas"
  ]
);


resultados.Q03 =
  q03;


// ============================================================
// Q04. TIPO DE VINO Y QUALITY
// ============================================================

titulo(
  "Q04. TIPO DE VINO Y QUALITY"
);


const q04Base =
  particiones.aggregate(
    [
      {
        $group: {
          _id: {
            particion:
              "$particion",

            tipo_vino:
              "$tipo_vino",

            quality:
              "$quality"
          },

          filas: {
            $sum: 1
          }
        }
      },

      {
        $project: {
          _id: 0,

          particion:
            "$_id.particion",

          tipo_vino:
            "$_id.tipo_vino",

          quality:
            "$_id.quality",

          filas: 1
        }
      }
    ]
  ).toArray();


const totalesParticionTipo =
  {};


for (
  const fila
  of q04Base
) {

  const clave =
    `${fila.particion}|${fila.tipo_vino}`;

  totalesParticionTipo[
    clave
  ] =
    (
      totalesParticionTipo[
        clave
      ]
      || 0
    )
    +
    fila.filas;
}


const q04 =
  q04Base.map(
    fila => {

      const clave =
        `${fila.particion}|${fila.tipo_vino}`;

      return {
        particion:
          fila.particion,

        tipo_vino:
          fila.tipo_vino,

        quality:
          fila.quality,

        filas:
          fila.filas,

        porcentaje_particion_tipo:
          Math.round(
            (
              fila.filas
              /
              totalesParticionTipo[
                clave
              ]
              *
              100
            )
            *
            10000
          )
          /
          10000
      };
    }
  );


q04.sort(
  (a, b) =>
    ordenParticion[
      a.particion
    ]
    -
    ordenParticion[
      b.particion
    ]
    ||
    a.tipo_vino.localeCompare(
      b.tipo_vino
    )
    ||
    a.quality
    - b.quality
);


printjson(
  q04
);


guardarCSV(
  "04_tipo_vino_quality_h4.csv",
  q04,
  [
    "particion",
    "tipo_vino",
    "quality",
    "filas",
    "porcentaje_particion_tipo"
  ]
);


resultados.Q04 =
  q04;


// ============================================================
// Q05. PERFIL ESTADISTICO
// ============================================================

titulo(
  "Q05. PERFIL ESTADISTICO"
);


const q05 =
  perfil.find(
    {},
    {
      _id: 0,
      origen: 0
    }
  ).toArray();


q05.sort(
  (a, b) =>
    ordenParticion[
      a.particion
    ]
    -
    ordenParticion[
      b.particion
    ]
    ||
    a.variable.localeCompare(
      b.variable
    )
);


printjson(
  q05
);


guardarCSV(
  "05_perfil_variables_h4.csv",
  q05,
  [
    "particion",
    "variable",
    "n",
    "media",
    "mediana",
    "desviacion_estandar",
    "minimo",
    "q25",
    "q75",
    "maximo",
    "iqr"
  ]
);


resultados.Q05 =
  q05;


// ============================================================
// FIN BLOQUE 1/3
// El siguiente bloque comienza en Q06.
// ============================================================


// ============================================================
// Q06. RESUMEN POR TIPO DE VINO
// ============================================================

titulo(
  "Q06. RESUMEN POR TIPO DE VINO"
);

const q06Base =
  particiones.aggregate(
    [
      {
        $group: {
          _id: {
            particion:
              "$particion",

            tipo_vino:
              "$tipo_vino"
          },

          filas: {
            $sum: 1
          },

          quality_media: {
            $avg: "$quality"
          },

          quality_min: {
            $min: "$quality"
          },

          quality_max: {
            $max: "$quality"
          },

          alcohol_medio: {
            $avg: "$alcohol"
          },

          density_media: {
            $avg: "$density"
          },

          volatile_acidity_media: {
            $avg: "$volatile_acidity"
          },

          chlorides_media: {
            $avg: "$chlorides"
          }
        }
      },

      {
        $project: {
          _id: 0,

          particion:
            "$_id.particion",

          tipo_vino:
            "$_id.tipo_vino",

          filas: 1,

          quality_media: 1,

          quality_min: 1,

          quality_max: 1,

          alcohol_medio: 1,

          density_media: 1,

          volatile_acidity_media: 1,

          chlorides_media: 1
        }
      }
    ]
  ).toArray();


const q06 =
  q06Base.map(
    fila => {

      const documentos =
        particiones.find(
          {
            particion:
              fila.particion,

            tipo_vino:
              fila.tipo_vino
          },
          {
            _id: 0,
            quality: 1
          }
        ).toArray();

      const valores =
        documentos.map(
          documento =>
            documento.quality
        );

      return {
        particion:
          fila.particion,

        tipo_vino:
          fila.tipo_vino,

        filas:
          fila.filas,

        quality_media:
          fila.quality_media,

        quality_mediana:
          mediana(
            valores
          ),

        quality_std:
          desviacionMuestral(
            valores
          ),

        quality_min:
          fila.quality_min,

        quality_max:
          fila.quality_max,

        alcohol_medio:
          fila.alcohol_medio,

        density_media:
          fila.density_media,

        volatile_acidity_media:
          fila.volatile_acidity_media,

        chlorides_media:
          fila.chlorides_media
      };
    }
  );


q06.sort(
  (a, b) =>
    ordenParticion[
      a.particion
    ]
    -
    ordenParticion[
      b.particion
    ]
    ||
    a.tipo_vino.localeCompare(
      b.tipo_vino
    )
);


printjson(
  q06
);


guardarCSV(
  "06_resumen_tipo_vino_h4.csv",
  q06,
  [
    "particion",
    "tipo_vino",
    "filas",
    "quality_media",
    "quality_mediana",
    "quality_std",
    "quality_min",
    "quality_max",
    "alcohol_medio",
    "density_media",
    "volatile_acidity_media",
    "chlorides_media"
  ]
);


resultados.Q06 =
  q06;


// ============================================================
// Q07. CORRELACIONES CON QUALITY
// ============================================================

titulo(
  "Q07. CORRELACIONES CON QUALITY"
);


const variables = [
  "fixed_acidity",
  "volatile_acidity",
  "citric_acid",
  "residual_sugar",
  "chlorides",
  "free_sulfur_dioxide",
  "total_sulfur_dioxide",
  "density",
  "ph",
  "sulphates",
  "alcohol"
];


const nombresVariables = {
  fixed_acidity:
    "fixed acidity",

  volatile_acidity:
    "volatile acidity",

  citric_acid:
    "citric acid",

  residual_sugar:
    "residual sugar",

  chlorides:
    "chlorides",

  free_sulfur_dioxide:
    "free sulfur dioxide",

  total_sulfur_dioxide:
    "total sulfur dioxide",

  density:
    "density",

  ph:
    "pH",

  sulphates:
    "sulphates",

  alcohol:
    "alcohol"
};


const q07 = [];


for (
  const nombreParticion
  of [
    "train",
    "validation",
    "test"
  ]
) {

  const datos =
    documentosParticion(
      nombreParticion
    );

  const quality =
    datos.map(
      documento =>
        Number(
          documento.quality
        )
    );

  for (
    const variable
    of variables
  ) {

    const valores =
      datos.map(
        documento =>
          Number(
            documento[
              variable
            ]
          )
      );

    const valor =
      correlacion(
        valores,
        quality
      );

    q07.push(
      {
        particion:
          nombreParticion,

        variable:
          nombresVariables[
            variable
          ],

        correlacion_quality:
          valor,

        abs_correlacion_quality:
          Math.abs(
            valor
          )
      }
    );
  }
}


q07.sort(
  (a, b) =>
    ordenParticion[
      a.particion
    ]
    -
    ordenParticion[
      b.particion
    ]
    ||
    b.abs_correlacion_quality
    -
    a.abs_correlacion_quality
    ||
    a.variable.localeCompare(
      b.variable
    )
);


printjson(
  q07
);


guardarCSV(
  "07_correlaciones_quality_h4.csv",
  q07,
  [
    "particion",
    "variable",
    "correlacion_quality",
    "abs_correlacion_quality"
  ]
);


resultados.Q07 =
  q07;


// ============================================================
// Q08. MEDIAS POR QUALITY
// ============================================================

titulo(
  "Q08. MEDIAS POR QUALITY"
);


const q08 =
  particiones.aggregate(
    [
      {
        $group: {
          _id: {
            particion:
              "$particion",

            tipo_vino:
              "$tipo_vino",

            quality:
              "$quality"
          },

          filas: {
            $sum: 1
          },

          fixed_acidity_media: {
            $avg:
              "$fixed_acidity"
          },

          volatile_acidity_media: {
            $avg:
              "$volatile_acidity"
          },

          citric_acid_media: {
            $avg:
              "$citric_acid"
          },

          residual_sugar_media: {
            $avg:
              "$residual_sugar"
          },

          chlorides_media: {
            $avg:
              "$chlorides"
          },

          free_sulfur_dioxide_media: {
            $avg:
              "$free_sulfur_dioxide"
          },

          total_sulfur_dioxide_media: {
            $avg:
              "$total_sulfur_dioxide"
          },

          density_media: {
            $avg:
              "$density"
          },

          ph_media: {
            $avg:
              "$ph"
          },

          sulphates_media: {
            $avg:
              "$sulphates"
          },

          alcohol_media: {
            $avg:
              "$alcohol"
          }
        }
      },

      {
        $project: {
          _id: 0,

          particion:
            "$_id.particion",

          tipo_vino:
            "$_id.tipo_vino",

          quality:
            "$_id.quality",

          filas: 1,

          fixed_acidity_media: 1,

          volatile_acidity_media: 1,

          citric_acid_media: 1,

          residual_sugar_media: 1,

          chlorides_media: 1,

          free_sulfur_dioxide_media: 1,

          total_sulfur_dioxide_media: 1,

          density_media: 1,

          ph_media: 1,

          sulphates_media: 1,

          alcohol_media: 1
        }
      }
    ]
  ).toArray();


q08.sort(
  (a, b) =>
    ordenParticion[
      a.particion
    ]
    -
    ordenParticion[
      b.particion
    ]
    ||
    a.tipo_vino.localeCompare(
      b.tipo_vino
    )
    ||
    a.quality
    - b.quality
);


printjson(
  q08
);


guardarCSV(
  "08_medias_por_quality_h4.csv",
  q08,
  [
    "particion",
    "tipo_vino",
    "quality",
    "filas",
    "fixed_acidity_media",
    "volatile_acidity_media",
    "citric_acid_media",
    "residual_sugar_media",
    "chlorides_media",
    "free_sulfur_dioxide_media",
    "total_sulfur_dioxide_media",
    "density_media",
    "ph_media",
    "sulphates_media",
    "alcohol_media"
  ]
);


resultados.Q08 =
  q08;


// ============================================================
// Q09. CALIDAD EXTREMA
// ============================================================

titulo(
  "Q09. CALIDAD EXTREMA"
);


const q09 =
  q03.filter(
    fila =>
      [
        3,
        8,
        9
      ].includes(
        fila.quality
      )
  );


printjson(
  q09
);


guardarCSV(
  "09_calidad_extrema_h4.csv",
  q09,
  [
    "particion",
    "quality",
    "filas"
  ]
);


resultados.Q09 =
  q09;


// ============================================================
// Q10. DUPLICADOS ADICIONALES
// ============================================================

titulo(
  "Q10. DUPLICADOS ADICIONALES"
);


const q10 =
  q02.map(
    fila => (
      {
        particion:
          fila.particion,

        filas:
          fila.filas,

        grupos_unicos:
          fila.grupos_unicos,

        duplicados_adicionales:
          fila.filas
          -
          fila.grupos_unicos
      }
    )
  );


printjson(
  q10
);


guardarCSV(
  "10_duplicados_particion_h4.csv",
  q10,
  [
    "particion",
    "filas",
    "grupos_unicos",
    "duplicados_adicionales"
  ]
);


resultados.Q10 =
  q10;


// ============================================================
// FIN BLOQUE 2/3
// El siguiente bloque comienza en Q11.
// ============================================================



// ============================================================
// Q11. CONTROL ANTI-FUGA
// ============================================================

titulo(
  "Q11. CONTROL ANTI-FUGA"
);


const fuga =
  particiones.aggregate(
    [
      {
        $group: {
          _id:
            "$grupo_duplicado",

          particiones: {
            $addToSet:
              "$particion"
          }
        }
      },

      {
        $project: {
          numero_particiones: {
            $size:
              "$particiones"
          }
        }
      },

      {
        $match: {
          numero_particiones: {
            $gt: 1
          }
        }
      },

      {
        $count:
          "total"
      }
    ]
  ).toArray();


const q11 = [
  {
    grupos_con_fuga:
      fuga.length > 0
        ? fuga[0].total
        : 0
  }
];


printjson(
  q11
);


guardarCSV(
  "11_control_fuga_h4.csv",
  q11,
  [
    "grupos_con_fuga"
  ]
);


resultados.Q11 =
  q11;


// ============================================================
// Q12. PARAMETROS DEL PIPELINE
// ============================================================

titulo(
  "Q12. PARAMETROS DEL PIPELINE"
);


const q12 =
  parametros.find(
    {},
    {
      _id: 0
    }
  ).toArray();


q12.sort(
  (a, b) => {

    const ordenA =
      a.tipo_variable
      === "numerica"
        ? 1
        : 2;

    const ordenB =
      b.tipo_variable
      === "numerica"
        ? 1
        : 2;

    return (
      ordenA
      - ordenB
      ||
      a.variable.localeCompare(
        b.variable
      )
    );
  }
);


printjson(
  q12
);


guardarCSV(
  "12_parametros_pipeline_h4.csv",
  q12,
  [
    "variable",
    "tipo_variable",
    "transformacion",
    "media_train",
    "escala_train",
    "origen_ajuste"
  ]
);


resultados.Q12 =
  q12;


// ============================================================
// Q13. VALIDACIONES
// ============================================================

titulo(
  "Q13. VALIDACIONES"
);


const q13 =
  validaciones.find(
    {},
    {
      _id: 0
    }
  )
  .sort(
    {
      validacion: 1
    }
  )
  .toArray();


printjson(
  q13
);


guardarCSV(
  "13_validaciones_h4.csv",
  q13,
  [
    "validacion",
    "resultado",
    "esperado",
    "ok",
    "origen"
  ]
);


resultados.Q13 =
  q13;


// ============================================================
// Q14. DATASET PARA DASHBOARDS
// ============================================================

titulo(
  "Q14. DATASET PARA DASHBOARDS"
);


const q14 =
  dashboard.find(
    {},
    {
      _id: 0
    }
  ).toArray();


q14.sort(
  (a, b) =>
    ordenParticion[
      a.particion
    ]
    -
    ordenParticion[
      b.particion
    ]
    ||
    a.tipo_vino.localeCompare(
      b.tipo_vino
    )
    ||
    a.quality
    - b.quality
);


printjson(
  q14
);


guardarCSV(
  "14_dashboard_quality_h4.csv",
  q14,
  [
    "particion",
    "tipo_vino",
    "quality",
    "filas",
    "grupos_unicos",
    "alcohol_medio",
    "density_media",
    "volatile_acidity_media",
    "chlorides_media",
    "residual_sugar_media",
    "sulphates_media"
  ]
);


resultados.Q14 =
  q14;


// ============================================================
// Q15. RESUMEN FINAL
// ============================================================

titulo(
  "Q15. RESUMEN FINAL"
);


const validacionesOK =
  validaciones.countDocuments(
    {
      ok: true
    }
  );


const validacionesError =
  validaciones.countDocuments(
    {
      ok: false
    }
  );


const q15 = [
  {
    filas_totales:
      totalDocumentos,

    wine_id_unicos:
      wineIdsUnicos,

    grupos_unicos:
      gruposUnicos,

    validaciones_ok:
      validacionesOK,

    validaciones_error:
      validacionesError,

    perfiles_variables:
      perfil.countDocuments(
        {}
      ),

    parametros_pipeline:
      parametros.countDocuments(
        {}
      ),

    filas_dashboard:
      dashboard.countDocuments(
        {}
      )
  }
];


printjson(
  q15
);


guardarCSV(
  "15_resumen_final_h4.csv",
  q15,
  [
    "filas_totales",
    "wine_id_unicos",
    "grupos_unicos",
    "validaciones_ok",
    "validaciones_error",
    "perfiles_variables",
    "parametros_pipeline",
    "filas_dashboard"
  ]
);


resultados.Q15 =
  q15;


// ============================================================
// EXPORTACION GENERAL
// ============================================================

titulo(
  "EXPORTACION GENERAL"
);


guardarJSON(
  "taller_h4_wine_mongodb.json",
  resultados
);


fs.writeFileSync(
  path.join(
    salidaTXT,
    "taller_h4_wine_mongodb.txt"
  ),

  [
    "H4 - Taller MongoDB Wine",
    "=".repeat(50),

    "Consultas ejecutadas: 15",

    "CSV generados: 15",

    `Filas: ${totalDocumentos}`,

    `wine_id unicos: ${wineIdsUnicos}`,

    `Grupos unicos: ${gruposUnicos}`,

    `Validaciones OK: ${validacionesOK}`,

    `Validaciones ERROR: ${validacionesError}`,

    `Perfiles variables: ${perfil.countDocuments({})}`,

    `Parametros pipeline: ${parametros.countDocuments({})}`,

    `Filas dashboard: ${dashboard.countDocuments({})}`
  ].join("\n") + "\n",

  "utf8"
);


// ============================================================
// COMPROBACIONES FINALES
// ============================================================

if (
  totalDocumentos !== 6497
) {
  throw new Error(
    "Q15: filas_totales incorrecto."
  );
}


if (
  wineIdsUnicos !== 6497
) {
  throw new Error(
    "Q15: wine_id_unicos incorrecto."
  );
}


if (
  gruposUnicos !== 5320
) {
  throw new Error(
    "Q15: grupos_unicos incorrecto."
  );
}


if (
  validacionesError !== 0
) {
  throw new Error(
    "Existen validaciones MongoDB con error."
  );
}


if (
  perfil.countDocuments({})
  !== 36
) {
  throw new Error(
    "Se esperaban 36 perfiles."
  );
}


if (
  parametros.countDocuments({})
  !== 12
) {
  throw new Error(
    "Se esperaban 12 parametros del pipeline."
  );
}


if (
  dashboard.countDocuments({})
  !== 39
) {
  throw new Error(
    "Se esperaban 39 documentos de dashboard."
  );
}


// ============================================================
// FINAL
// ============================================================

print("");

print(
  "=".repeat(72)
);

print(
  "TALLER H4 MONGODB COMPLETADO"
);

print(
  "15 consultas ejecutadas"
);

print(
  "15 CSV generados"
);

print(
  `Filas: ${totalDocumentos}`
);

print(
  `wine_id unicos: ${wineIdsUnicos}`
);

print(
  `Grupos unicos: ${gruposUnicos}`
);

print(
  `Validaciones OK: ${validacionesOK}`
);

print(
  `Validaciones ERROR: ${validacionesError}`
);

print(
  `Perfiles variables: ${perfil.countDocuments({})}`
);

print(
  `Parametros pipeline: ${parametros.countDocuments({})}`
);

print(
  `Filas dashboard: ${dashboard.countDocuments({})}`
);

print(
  "=".repeat(72)
);
