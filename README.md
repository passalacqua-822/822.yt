# 822.YT

Petite app Mac pour télécharger une vidéo YouTube dans la meilleure qualité disponible
(jusqu'à la 4K), en un fichier qui s'ouvre partout : QuickTime, Premiere Pro, iPhone, TV.

## Utilisation

1. Colle le lien de la vidéo dans le champ.
2. Clique sur **Analyser** : l'app affiche le titre et les qualités disponibles.
3. Choisis la qualité et le format, puis **Télécharger**.
   Le fichier arrive sur le **Bureau** (bouton « Changer… » pour un autre dossier).
   À chaque ouverture, l'app repart des réglages par défaut.

## Options

- **Format** : **Vidéo** ou **Son** (.M4A, son AAC qui s'ouvre dans tous les logiciels).
- **Compatibilité** :
  - **Compression .MP4** (par défaut) : l'app télécharge le meilleur flux YouTube (VP9 ou AV1),
    puis le reconvertit en HEVC 10 bits avec la puce du Mac, à environ 2,5 fois le débit d'origine :
    aucune perte visible, et le fichier s'ouvre dans QuickTime, Premiere Pro et sur iPhone.
  - **Brut .MKV** : le fichier de YouTube tel quel, sans aucune reconversion (Premiere Pro ne l'ouvre pas).
- **Taille** : l'app estime la taille du fichier et vérifie qu'il reste assez de place avant de commencer.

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
