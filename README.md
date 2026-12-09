# 822.YT

Petite app Mac pour télécharger une vidéo YouTube dans la meilleure qualité disponible
(jusqu'à la 4K), en un fichier qui s'ouvre partout : QuickTime, Premiere Pro, iPhone, TV.

## Utilisation

1. Copie le lien de la vidéo (l'app le colle toute seule à l'ouverture).
2. Clique sur **Analyser** : l'app affiche le titre et les qualités disponibles.
3. Choisis la qualité et le format, puis **Télécharger**.
   Le fichier arrive sur le **Bureau** (bouton « Changer… » pour un autre dossier, l'app s'en souvient).

## Options

- **Vidéo .MP4** ou **Son seul .M4A**.
- **Lisible partout** (activé par défaut) : en 2K et 4K, YouTube ne fournit que du VP9 ou de l'AV1,
  que QuickTime et Premiere ne lisent pas toujours. L'app les reconvertit en HEVC avec la puce du Mac,
  à débit élevé. Jusqu'en 1080p, elle prend directement le H.264 de YouTube, sans reconversion.
- Désactivé : le fichier YouTube brut (.mkv, VP9 ou AV1), sans aucune perte.

Le moteur de téléchargement (yt-dlp) se met à jour tout seul à chaque ouverture,
car YouTube change souvent son fonctionnement. Le bouton « Vérifier les mises à jour » relance la vérification.

## Installation

1. Télécharge **822.YT.zip** dans la page *Releases* (version « latest »).
2. Décompresse et glisse **822.YT** dans le dossier Applications.
3. Première ouverture : clic droit sur l'app → **Ouvrir** → **Ouvrir**
   (ou Réglages Système › Confidentialité et sécurité › « Ouvrir quand même »).
   L'app n'est pas signée par Apple, c'est normal.

Outils intégrés : [yt-dlp](https://github.com/yt-dlp/yt-dlp) (Unlicense), [Deno](https://deno.com) (MIT),
ffmpeg et ffprobe (builds statiques de ffmpeg.martin-riedl.de, licence GPL).
